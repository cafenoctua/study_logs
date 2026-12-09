"""Map a parsed semantic manifest onto a BigQuery property graph definition.

Rules (see README for the reasoning):

* node table = one semantic model; KEY = its primary entity (or the first unique entity if there is no primary)
* edge table = foreign entity on A that names the key entity of B -> many-to-one edge A -> B,
  defined on A's own table: SOURCE KEY (A key) REFERENCES A, DESTINATION KEY (fk) REFERENCES B
* simple metric with a supported agg -> MEASURE(<AGG>(expr)) AS <metric name> on the owning node
* ratio / derived / cumulative / conversion -> not generated, listed in the report
* node alias / label = semantic model ``config.meta.gen_graph.label`` (default: the semantic model name);
  MEASURE name = metric ``config.meta.gen_graph.measure_name`` (default: the metric name).
  Edges and REFERENCES use the labels. Duplicate labels, duplicate MEASURE names and a MEASURE sharing
  its name with a regular property anywhere in the graph are errors (CREATE PROPERTY GRAPH rejects the last).
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

from gen_graph.manifest import GenGraphError, Metric, SemanticManifest, SemanticModel

IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")

NOT_GENERATED_TYPES = {
    "ratio": "ratio は Measures に生成しない（MetricFlow 側に残す）",
    "derived": "derived は Measures に生成しない（MetricFlow 側に残す）",
    "cumulative": "cumulative は Measures に生成しない（MetricFlow 側に残す）",
    "conversion": "conversion は Measures に生成しない（MetricFlow 側に残す）",
}

# MetricFlow agg -> BigQuery measure aggregate. Measures support SUM / AVG / COUNT / MIN / MAX (+ DISTINCT).
UNSUPPORTED_AGGS = {
    "percentile": "percentile は BigQuery Measures の集計関数にない",
    "median": "median は BigQuery Measures の集計関数にない",
}

COUNT_ALL_EXPRS = {"1", "*"}


def is_identifier(expr: str) -> bool:
    return bool(IDENT_RE.match(expr))


@dataclass(frozen=True)
class Property:
    name: str
    sql: str  # either a bare column, or "<expr> AS <name>"
    description: str | None = None


@dataclass(frozen=True)
class MeasureProperty:
    name: str  # MEASURE name in the graph
    sql: str  # the aggregate inside MEASURE(...)
    description: str | None
    metric_type_source: str
    metric_name: str = ""  # the MetricFlow metric it came from (differs from name when overridden)


@dataclass
class Node:
    alias: str  # alias and label in the graph
    ref_name: str
    key: str
    semantic_model: str = ""  # the semantic model it came from (differs from alias when overridden)
    properties: list[Property] = field(default_factory=list)
    measures: list[MeasureProperty] = field(default_factory=list)


@dataclass(frozen=True)
class Edge:
    alias: str
    ref_name: str
    key: str
    source_alias: str
    source_key: str
    destination_alias: str
    destination_column: str
    destination_key: str
    entity: str


@dataclass
class Report:
    graph_name: str
    shape: str
    nodes: list[Node] = field(default_factory=list)
    edges: list[Edge] = field(default_factory=list)
    skipped_metrics: list[tuple[str, str, str]] = field(default_factory=list)  # (name, type, reason)
    skipped_edges: list[str] = field(default_factory=list)
    skipped_models: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    roots: list[str] = field(default_factory=list)


@dataclass
class PropertyGraph:
    name: str
    nodes: list[Node]
    edges: list[Edge]
    report: Report


# --- measure expressions --------------------------------------------------------------------------


def measure_sql(agg: str, expr: str, key: str) -> tuple[str | None, str | None]:
    """Return (aggregate SQL, note) for a MetricFlow agg, or (None, reason) when unsupported."""
    e = expr.strip()
    if agg in UNSUPPORTED_AGGS:
        return None, UNSUPPORTED_AGGS[agg]
    if agg in ("sum", "count") and e in COUNT_ALL_EXPRS:
        # Measures reject COUNT(*) / COUNT(1); counting the node key gives the same row count.
        return f"COUNT({key})", f"{agg.upper()}({e}) を COUNT({key}) に置き換えた（measure では COUNT(*) / COUNT(1) が使えない）"
    if agg == "sum":
        return f"SUM({e})", None
    if agg == "min":
        return f"MIN({e})", None
    if agg == "max":
        return f"MAX({e})", None
    if agg == "average":
        return f"AVG({e})", None
    if agg == "count":
        return f"COUNT({e})", None
    if agg == "count_distinct":
        return f"COUNT(DISTINCT {e})", None
    if agg == "sum_boolean":
        # Same rewrite MetricFlow applies (dbt-semantic-interfaces BooleanAggregationRule).
        return f"SUM(CASE WHEN {e} THEN 1 ELSE 0 END)", None
    return None, f"agg '{agg}' は対応していない"


_SQL_WORDS = {
    # keywords / literals
    "AND", "OR", "NOT", "NULL", "IS", "IN", "CASE", "WHEN", "THEN", "ELSE", "END", "AS", "TRUE", "FALSE",
    "DISTINCT", "LIKE", "BETWEEN", "INTERVAL", "IGNORE", "RESPECT", "NULLS", "ESCAPE",
    # types (CAST(x AS INT64))
    "INT64", "INT", "INTEGER", "FLOAT64", "NUMERIC", "BIGNUMERIC", "DECIMAL", "STRING", "BOOL", "BOOLEAN",
    "BYTES", "DATE", "DATETIME", "TIME", "TIMESTAMP", "JSON",
    # date parts
    "MICROSECOND", "MILLISECOND", "SECOND", "MINUTE", "HOUR", "DAY", "DAYOFWEEK", "DAYOFYEAR", "WEEK",
    "ISOWEEK", "MONTH", "QUARTER", "YEAR", "ISOYEAR",
    # niladic functions
    "CURRENT_DATE", "CURRENT_DATETIME", "CURRENT_TIME", "CURRENT_TIMESTAMP",
}
_TOKEN_RE = re.compile(r"`([^`]+)`|'(?:[^'\\]|\\.)*'|\"(?:[^\"\\]|\\.)*\"|([A-Za-z_][A-Za-z0-9_.]*)(\s*\()?")


def referenced_columns(expr: str) -> list[str]:
    """Best-effort list of column names an SQL expression refers to (string literals, keywords and
    function names are dropped). Used to make sure every column a measure uses is also a property."""
    out: list[str] = []
    for m in _TOKEN_RE.finditer(expr):
        quoted, ident, call = m.group(1), m.group(2), m.group(3)
        name = quoted or ident
        if not name or call:
            continue
        name = name.split(".")[-1]
        if name.upper() in _SQL_WORDS or not is_identifier(name):
            continue
        if name not in out:
            out.append(name)
    return out


# --- graph building ---------------------------------------------------------------------------------


def _key_entity(model: SemanticModel, report: Report):
    primaries = [e for e in model.entities if e.type == "primary"]
    if primaries:
        return primaries[0]
    uniques = [e for e in model.entities if e.type == "unique"]
    if uniques:
        report.notes.append(
            f"{model.name}: primary entity がないので unique entity '{uniques[0].name}' を KEY にした"
        )
        return uniques[0]
    return None


def _add_property(node: Node, prop: Property, origin: str) -> None:
    for i, existing in enumerate(node.properties):
        if existing.name == prop.name:
            if existing.sql != prop.sql:
                raise GenGraphError(
                    f"{node.alias}: プロパティ名 '{prop.name}' が別の式で重複している"
                    f"（'{existing.sql}' と '{prop.sql}'、{origin}）"
                )
            if existing.description is None and prop.description:
                node.properties[i] = Property(name=existing.name, sql=existing.sql, description=prop.description)
            return
    node.properties.append(prop)


def build_graph(
    manifest: SemanticManifest,
    graph_name: str,
    include: list[str] | None = None,
) -> PropertyGraph:
    if not is_identifier(graph_name):
        raise GenGraphError(f"graph 名は識別子にする（英数字と _）: {graph_name}")

    report = Report(graph_name=graph_name, shape=manifest.shape)
    all_models = manifest.semantic_models

    if include:
        unknown = [n for n in include if n not in all_models]
        if unknown:
            raise GenGraphError(f"--include-semantic-models に存在しない semantic model がある: {', '.join(unknown)}")
        selected = {n: all_models[n] for n in include}
    else:
        selected = dict(all_models)

    # 1. nodes (keyed by semantic model name; Node.alias is the label)
    nodes: dict[str, Node] = {}
    key_entity_name: dict[str, str] = {}
    label_owner: dict[str, str] = {}
    for name in sorted(selected):
        model = selected[name]
        if not is_identifier(model.label):
            what = "config.meta.gen_graph.label" if model.label != model.name else "semantic model 名"
            raise GenGraphError(f"{model.name}: {what}がエイリアスに使えない: {model.label}")
        if model.label in label_owner:
            raise GenGraphError(
                f"ノードのラベルが重複する: '{model.label}'（semantic model {label_owner[model.label]} と {model.name}）。"
                f"--include-semantic-models で対象を絞るか、config.meta.gen_graph.label を変える"
            )
        label_owner[model.label] = model.name
        key = _key_entity(model, report)
        if key is None:
            report.skipped_models.append(f"{model.name}: primary / unique entity がないのでノードにできない")
            continue
        if not is_identifier(key.expr):
            report.skipped_models.append(
                f"{model.name}: KEY の entity '{key.name}' の expr が列名ではない（{key.expr}）"
            )
            continue
        if model.ref_source != "node_relation.alias":
            report.notes.append(f"{model.name}: ref('{model.ref_name}') は {model.ref_source} から決めた")
        if model.label != model.name:
            report.notes.append(f"{model.name}: ラベルは meta.gen_graph.label から決めた（{model.label}）")
        node = Node(alias=model.label, ref_name=model.ref_name, key=key.expr, semantic_model=model.name)
        for ent in model.entities:
            if is_identifier(ent.expr):
                prop = Property(name=ent.expr, sql=ent.expr, description=ent.description)
            else:
                prop = Property(name=ent.name, sql=f"{ent.expr} AS {ent.name}", description=ent.description)
            _add_property(node, prop, f"entity {ent.name}")
            if ent.type == "natural":
                report.notes.append(f"{model.name}: natural entity '{ent.name}' はキーにもエッジにもしない（SCD2 用）")
        for dim in model.dimensions:
            sql = dim.name if dim.expr == dim.name else f"{dim.expr} AS {dim.name}"
            _add_property(node, Property(name=dim.name, sql=sql, description=dim.description), f"dimension {dim.name}")
        nodes[model.name] = node
        key_entity_name[model.name] = key.name

    # 2. measures from simple metrics
    for metric in sorted(manifest.metrics, key=lambda m: m.name):
        _place_metric(metric, nodes, all_models, report)
    for node in nodes.values():
        _expose_measure_columns(node, report)
    _check_property_names(nodes)

    # 3. edges (aliases and REFERENCES use the node labels)
    edges: list[Edge] = []
    aliases = {n.alias for n in nodes.values()}
    for name in sorted(nodes):
        model = selected[name]
        node = nodes[name]
        for ent in model.entities:
            if ent.type != "foreign":
                continue
            targets = sorted(t for t, k in key_entity_name.items() if k == ent.name and t != name)
            if not targets:
                owners = sorted(
                    m.name
                    for m in all_models.values()
                    if m.name != name and any(e.name == ent.name and e.type in ("primary", "unique") for e in m.entities)
                )
                where = f"（{', '.join(owners)} はグラフの対象外）" if owners else "（参照先の semantic model がない）"
                report.skipped_edges.append(f"{name}.{ent.name}: 参照先ノードがない{where}")
                continue
            if not is_identifier(ent.expr):
                report.skipped_edges.append(f"{name}.{ent.name}: foreign entity の expr が列名ではない（{ent.expr}）")
                continue
            if len(targets) > 1:
                report.warnings.append(
                    f"{name}.{ent.name}: 同じ entity を KEY に持つノードが複数ある（{', '.join(targets)}）。すべてにエッジを張った"
                )
            for target in targets:
                alias = f"{node.alias}_to_{nodes[target].alias}"
                if alias in aliases:
                    raise GenGraphError(f"エッジのエイリアスが重複する: {alias}")
                aliases.add(alias)
                edges.append(
                    Edge(
                        alias=alias,
                        ref_name=node.ref_name,
                        key=node.key,
                        source_alias=node.alias,
                        source_key=node.key,
                        destination_alias=nodes[target].alias,
                        destination_column=ent.expr,
                        destination_key=nodes[target].key,
                        entity=ent.name,
                    )
                )

    if not nodes:
        raise GenGraphError("ノードが1つもできなかった")

    # 4. roots (in-degree 0) for GRAPH_EXPAND
    indegree = {n.alias: 0 for n in nodes.values()}
    for e in edges:
        indegree[e.destination_alias] += 1
    report.roots = sorted(n for n, d in indegree.items() if d == 0)
    if len(report.roots) > 1:
        report.warnings.append(
            f"根（入次数 0 のノード）が複数ある: {', '.join(report.roots)}。GRAPH_EXPAND では start_node を指定する"
        )
    _warn_multiple_paths(report.roots, edges, report)

    report.nodes = sorted(nodes.values(), key=lambda n: n.alias)
    report.edges = edges
    return PropertyGraph(name=graph_name, nodes=report.nodes, edges=edges, report=report)


def _warn_multiple_paths(roots: list[str], edges: list[Edge], report: Report) -> None:
    """Warn when a root reaches the same node through more than one edge.

    GRAPH_EXPAND still runs (checked on BigQuery), but that node's columns are split per edge and
    renamed to <edge alias>_<node>_<property>, so a query has to pick one path explicitly."""
    out_edges: dict[str, list[Edge]] = {}
    for e in edges:
        out_edges.setdefault(e.source_alias, []).append(e)
    for root in roots:
        seen = {root}
        stack = [root]
        incoming: dict[str, list[str]] = {}
        while stack:
            for e in out_edges.get(stack.pop(), []):
                incoming.setdefault(e.destination_alias, []).append(e.alias)
                if e.destination_alias not in seen:
                    seen.add(e.destination_alias)
                    stack.append(e.destination_alias)
        for node, aliases in sorted(incoming.items()):
            if len(aliases) > 1:
                report.warnings.append(
                    f"根 {root} から {node} に複数の経路でたどり着く（{', '.join(sorted(aliases))}）。"
                    f"GRAPH_EXPAND の {node} の列はエッジごとに分かれ、<エッジ名>_{node}_<プロパティ> という名前になる"
                )


def _place_metric(metric: Metric, nodes: dict[str, Node], all_models: dict[str, SemanticModel], report: Report) -> None:
    def skip(reason: str) -> None:
        report.skipped_metrics.append((metric.name, metric.type, reason))

    if metric.type in NOT_GENERATED_TYPES:
        skip(NOT_GENERATED_TYPES[metric.type])
        return
    if metric.type != "simple":
        skip(f"type '{metric.type}' は知らない")
        return
    if metric.is_private:
        skip("is_private の指標（MetricFlow が内部で作るもの）")
        return
    if metric.simple is None:
        skip(metric.unresolved_reason or "集計の定義が読めない")
        return
    s = metric.simple
    if s.has_filter:
        skip("filter 付きの simple 指標（measure の集計には WHERE が書けない）")
        return
    if s.has_non_additive_dimension:
        skip("non_additive_dimension 付き（半加法の指標は MEASURE にすると誤って足される）")
        return
    node = nodes.get(s.semantic_model)
    if node is None:
        if s.semantic_model in all_models:
            skip(f"semantic model '{s.semantic_model}' がグラフの対象外、またはノードにできない")
        else:
            skip(f"semantic model '{s.semantic_model}' が manifest にない")
        return
    agg_sql, note = measure_sql(s.agg, s.expr, node.key)
    if agg_sql is None:
        skip(note or "対応していない集計")
        return
    if note:
        report.notes.append(f"{metric.name}: {note}")
    if s.join_to_timespine or s.fill_nulls_with is not None:
        report.notes.append(f"{metric.name}: join_to_timespine / fill_nulls_with は Measures では無視される")

    if not is_identifier(metric.measure_name):
        raise GenGraphError(f"{metric.name}: config.meta.gen_graph.measure_name が識別子ではない: {metric.measure_name}")
    if metric.measure_name != metric.name:
        report.notes.append(f"{metric.name}: MEASURE 名は meta.gen_graph.measure_name から決めた（{metric.measure_name}）")
    node.measures.append(
        MeasureProperty(
            name=metric.measure_name,
            sql=agg_sql,
            description=metric.description,
            metric_type_source=s.source,
            metric_name=metric.name,
        )
    )


def _check_property_names(nodes: dict[str, Node]) -> None:
    """Property names are graph-wide in BigQuery: a MEASURE may not share its name with any other
    declaration, on any label (CREATE PROPERTY GRAPH fails with "Property '<name>' is defined as MEASURE,
    but there are other declarations with the same name"). Regular properties may repeat across labels."""
    measure_owner: dict[str, str] = {}
    for node in sorted(nodes.values(), key=lambda n: n.alias):
        for m in node.measures:
            where = f"{node.alias}（指標 {m.metric_name or m.name}）"
            if m.name in measure_owner:
                raise GenGraphError(f"MEASURE 名 '{m.name}' が重複する: {measure_owner[m.name]} と {where}")
            measure_owner[m.name] = where
    for node in sorted(nodes.values(), key=lambda n: n.alias):
        for p in node.properties:
            if p.name in measure_owner:
                raise GenGraphError(
                    f"プロパティ名 '{p.name}'（{node.alias}）が MEASURE 名（{measure_owner[p.name]}）とぶつかる。"
                    f"BigQuery では MEASURE と同じ名前のプロパティをグラフのどこにも置けない"
                )


def _expose_measure_columns(node: Node, report: Report) -> None:
    """Make every column a measure aggregates also a property (the BigQuery examples always do this).

    A column whose name equals a measure name cannot be added (one label cannot hold the same property
    name twice); the measure then refers to the bare column, which is reported for verification."""
    prop_names = {p.name for p in node.properties}
    measure_names = {m.name for m in node.measures}
    for measure in node.measures:
        for col in referenced_columns(measure.sql):
            if col in prop_names:
                continue
            if col in measure_names:
                report.warnings.append(
                    f"{node.alias}: 列 '{col}' は指標名と同じなのでプロパティにできない。"
                    f"MEASURE が列を直接参照できるかは BigQuery で要確認（指標名か expr を変えると避けられる）"
                )
                continue
            node.properties.append(Property(name=col, sql=col))
            prop_names.add(col)
            report.notes.append(f"{node.alias}: {measure.name} が参照する列 '{col}' をプロパティに追加した")
