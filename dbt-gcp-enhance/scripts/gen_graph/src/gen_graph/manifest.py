"""Read MetricFlow's semantic_manifest.json into small, shape-independent dataclasses.

Two shapes are supported (see README):

* legacy spec (dbt Core <= 1.11 style): semantic_models[].measures is populated and simple
  metrics point at a measure via ``type_params.measure``.
* new spec (dbt Fusion / dbt Core 1.12, ``semantic_model:`` in model YAML): semantic_models[].measures
  is empty and simple metrics carry ``type_params.metric_aggregation_params`` (agg, semantic_model, ...)
  with the expression in ``metric_aggregation_params.expr`` (Fusion) or ``type_params.expr``.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any


class GenGraphError(Exception):
    """Input or generation error that should stop the run."""


@dataclass(frozen=True)
class Entity:
    name: str
    type: str  # primary | foreign | unique | natural
    expr: str
    description: str | None = None


@dataclass(frozen=True)
class Dimension:
    name: str
    type: str  # categorical | time
    expr: str
    description: str | None = None


@dataclass(frozen=True)
class Measure:
    """A legacy-spec measure (only present in the legacy shape)."""

    name: str
    agg: str
    expr: str
    has_non_additive_dimension: bool = False


@dataclass(frozen=True)
class SemanticModel:
    name: str
    ref_name: str
    ref_source: str  # how ref_name was chosen (for the report)
    entities: tuple[Entity, ...]
    dimensions: tuple[Dimension, ...]
    measures: dict[str, Measure] = field(default_factory=dict)
    label: str = ""  # node table alias / label in the graph (config.meta.gen_graph.label or the name)

    def __post_init__(self) -> None:
        if not self.label:
            object.__setattr__(self, "label", self.name)


@dataclass(frozen=True)
class SimpleAgg:
    """What a simple metric aggregates, normalized across both manifest shapes."""

    semantic_model: str
    agg: str
    expr: str
    has_filter: bool
    has_non_additive_dimension: bool
    join_to_timespine: bool
    fill_nulls_with: int | None
    source: str  # "metric_aggregation_params" | "measure:<name>"


@dataclass(frozen=True)
class Metric:
    name: str
    type: str  # simple | ratio | derived | cumulative | conversion
    description: str | None
    is_private: bool
    simple: SimpleAgg | None  # only for type == simple and when resolvable
    unresolved_reason: str | None = None  # simple metric whose aggregation could not be resolved
    measure_name: str = ""  # MEASURE name in the graph (config.meta.gen_graph.measure_name or the name)

    def __post_init__(self) -> None:
        if not self.measure_name:
            object.__setattr__(self, "measure_name", self.name)


@dataclass(frozen=True)
class SemanticManifest:
    semantic_models: dict[str, SemanticModel]
    metrics: tuple[Metric, ...]
    shape: str  # "new" | "legacy" | "mixed" | "empty"


def load_manifest(path: str | Path) -> SemanticManifest:
    try:
        raw = json.loads(Path(path).read_text(encoding="utf-8"))
    except FileNotFoundError as e:
        raise GenGraphError(f"manifest が見つからない: {path}") from e
    except json.JSONDecodeError as e:
        raise GenGraphError(f"manifest の JSON が壊れている: {path}: {e}") from e
    return parse_manifest(raw)


def parse_manifest(raw: dict[str, Any]) -> SemanticManifest:
    if not isinstance(raw, dict) or "semantic_models" not in raw or "metrics" not in raw:
        raise GenGraphError("semantic_manifest.json の形ではない（semantic_models / metrics がない）")

    models: dict[str, SemanticModel] = {}
    for sm in raw.get("semantic_models") or []:
        model = _parse_semantic_model(sm)
        if model.name in models:
            raise GenGraphError(f"semantic model の名前が重複している: {model.name}")
        models[model.name] = model

    measure_owner: dict[str, tuple[str, Measure]] = {}
    for model in models.values():
        for m in model.measures.values():
            measure_owner[m.name] = (model.name, m)

    metrics = tuple(_parse_metric(m, measure_owner) for m in raw.get("metrics") or [])

    sources = {
        "new" if m.simple.source == "metric_aggregation_params" else "legacy"
        for m in metrics
        if m.simple is not None
    }
    shape = "empty" if not sources else ("mixed" if len(sources) > 1 else sources.pop())
    return SemanticManifest(semantic_models=models, metrics=metrics, shape=shape)


def _meta(obj: dict[str, Any]) -> dict[str, Any]:
    config = obj.get("config") or {}
    meta = config.get("meta") or {}
    return meta if isinstance(meta, dict) else {}


def _gen_graph_meta(obj: dict[str, Any]) -> dict[str, Any]:
    gen_meta = _meta(obj).get("gen_graph") or {}
    if not isinstance(gen_meta, dict):
        raise GenGraphError(f"{obj.get('name')}: config.meta.gen_graph は mapping にする")
    return gen_meta


def _override(obj: dict[str, Any], key: str) -> str | None:
    """``config.meta.gen_graph.<key>`` as a string, or None when it is not set."""
    value = _gen_graph_meta(obj).get(key)
    if value in (None, ""):
        return None
    if not isinstance(value, str):
        raise GenGraphError(f"{obj.get('name')}: config.meta.gen_graph.{key} は文字列にする（{value!r}）")
    return value


def resolve_ref_name(sm: dict[str, Any]) -> tuple[str, str]:
    """dbt model name to ref() for a semantic model.

    1. ``config.meta.gen_graph.ref`` on the semantic model (explicit override)
    2. ``node_relation.alias`` (equals the model name unless the model sets the dbt ``alias`` config)
    3. the semantic model name (Fusion names the semantic model after the model by default)
    """
    ref = _override(sm, "ref")
    if ref:
        return ref, "meta.gen_graph.ref"
    node_relation = sm.get("node_relation") or {}
    if node_relation.get("alias"):
        return str(node_relation["alias"]), "node_relation.alias"
    return str(sm["name"]), "semantic model name"


def _expr(obj: dict[str, Any]) -> str:
    expr = obj.get("expr")
    return str(expr) if expr not in (None, "") else str(obj["name"])


def _parse_semantic_model(sm: dict[str, Any]) -> SemanticModel:
    if "name" not in sm:
        raise GenGraphError("name のない semantic model がある")
    ref_name, ref_source = resolve_ref_name(sm)
    entities = tuple(
        Entity(name=e["name"], type=str(e["type"]).lower(), expr=_expr(e), description=e.get("description") or None)
        for e in sm.get("entities") or []
    )
    dimensions = tuple(
        Dimension(
            name=d["name"],
            type=str(d.get("type", "categorical")).lower(),
            expr=_expr(d),
            description=d.get("description") or None,
        )
        for d in sm.get("dimensions") or []
    )
    measures = {
        m["name"]: Measure(
            name=m["name"],
            agg=str(m["agg"]).lower(),
            expr=_expr(m),
            has_non_additive_dimension=bool(m.get("non_additive_dimension")),
        )
        for m in sm.get("measures") or []
    }
    return SemanticModel(
        name=sm["name"],
        ref_name=ref_name,
        ref_source=ref_source,
        entities=entities,
        dimensions=dimensions,
        measures=measures,
        label=_override(sm, "label") or sm["name"],
    )


def _has_filter(f: Any) -> bool:
    if not f:
        return False
    if isinstance(f, dict):
        return bool(f.get("where_filters"))
    return True


def _parse_metric(m: dict[str, Any], measure_owner: dict[str, tuple[str, Measure]]) -> Metric:
    name = m["name"]
    mtype = str(m.get("type", "")).lower()
    tp = m.get("type_params") or {}
    base = dict(
        name=name,
        type=mtype,
        description=m.get("description") or None,
        is_private=bool(tp.get("is_private")),
        measure_name=_override(m, "measure_name") or name,
    )
    if mtype != "simple":
        return Metric(simple=None, **base)

    metric_filter = _has_filter(m.get("filter"))
    agg_params = tp.get("metric_aggregation_params")
    if agg_params and agg_params.get("agg"):
        expr = agg_params.get("expr") or tp.get("expr") or name
        simple = SimpleAgg(
            semantic_model=agg_params["semantic_model"],
            agg=str(agg_params["agg"]).lower(),
            expr=str(expr),
            has_filter=metric_filter,
            has_non_additive_dimension=bool(agg_params.get("non_additive_dimension")),
            join_to_timespine=bool(tp.get("join_to_timespine")),
            fill_nulls_with=tp.get("fill_nulls_with"),
            source="metric_aggregation_params",
        )
        return Metric(simple=simple, **base)

    measure_input = tp.get("measure")
    if isinstance(measure_input, str):
        measure_input = {"name": measure_input}
    if measure_input and measure_input.get("name"):
        owner = measure_owner.get(measure_input["name"])
        if owner is None:
            return Metric(
                simple=None,
                unresolved_reason=f"measure '{measure_input['name']}' がどの semantic model にもない",
                **base,
            )
        model_name, measure = owner
        simple = SimpleAgg(
            semantic_model=model_name,
            agg=measure.agg,
            expr=measure.expr,
            has_filter=metric_filter or _has_filter(measure_input.get("filter")),
            has_non_additive_dimension=measure.has_non_additive_dimension,
            join_to_timespine=bool(measure_input.get("join_to_timespine") or tp.get("join_to_timespine")),
            fill_nulls_with=measure_input.get("fill_nulls_with", tp.get("fill_nulls_with")),
            source=f"measure:{measure.name}",
        )
        return Metric(simple=simple, **base)

    return Metric(
        simple=None,
        unresolved_reason="metric_aggregation_params も type_params.measure もない",
        **base,
    )
