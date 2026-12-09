"""Unit tests for individual mapping rules, on small inline manifests."""

import pytest

from gen_graph.graph import build_graph, measure_sql, referenced_columns
from gen_graph.manifest import GenGraphError, parse_manifest
from gen_graph.render import render_sql, sql_string


def sm(name, entities, dimensions=(), measures=(), alias=None, meta=None):
    out = {
        "name": name,
        "node_relation": {"alias": alias or name, "schema_name": "mart", "database": "p", "relation_name": ""},
        "entities": list(entities),
        "dimensions": list(dimensions),
        "measures": list(measures),
    }
    if meta:
        out["config"] = {"meta": meta}
    return out


def simple(name, model, agg, expr=None, agg_expr=None, **extra):
    tp = {"expr": expr, "metric_aggregation_params": {"semantic_model": model, "agg": agg, "expr": agg_expr}}
    tp.update(extra.pop("type_params", {}))
    return {"name": name, "type": "simple", "type_params": tp, **extra}


def build(models, metrics=(), include=None):
    return build_graph(parse_manifest({"semantic_models": models, "metrics": list(metrics)}), "g", include)


ORDERS = sm("orders", [{"name": "order", "type": "primary", "expr": "order_id"}])


# --- measure mapping --------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "agg, expr, expected",
    [
        ("sum", "amount", "SUM(amount)"),
        ("min", "amount", "MIN(amount)"),
        ("max", "amount", "MAX(amount)"),
        ("average", "amount", "AVG(amount)"),
        ("count", "order_id", "COUNT(order_id)"),
        ("count_distinct", "member_id", "COUNT(DISTINCT member_id)"),
        ("sum_boolean", "is_paid", "SUM(CASE WHEN is_paid THEN 1 ELSE 0 END)"),
        ("sum", "1", "COUNT(k)"),
        ("count", "1", "COUNT(k)"),
        ("count", "*", "COUNT(k)"),
    ],
)
def test_measure_sql_supported(agg, expr, expected):
    sql, _ = measure_sql(agg, expr, "k")
    assert sql == expected


@pytest.mark.parametrize("agg", ["median", "percentile", "something_new"])
def test_measure_sql_unsupported(agg):
    sql, reason = measure_sql(agg, "x", "k")
    assert sql is None and reason


def test_referenced_columns_drops_keywords_functions_and_literals():
    expr = "SUM(CASE WHEN status = 'paid' AND CAST(qty AS INT64) > 0 THEN `amount` ELSE NULL END)"
    assert referenced_columns(expr) == ["status", "qty", "amount"]


# --- manifest shapes ----------------------------------------------------------------------------------


def test_new_spec_expr_precedence():
    # Fusion writes metric_aggregation_params.expr; dbt-semantic-interfaces only has type_params.expr.
    g = build(
        [ORDERS],
        [
            simple("a", "orders", "sum", expr="from_type_params", agg_expr="from_agg_params"),
            simple("b", "orders", "sum", expr="from_type_params"),
            simple("c", "orders", "sum"),  # falls back to the metric name
        ],
    )
    measures = {m.name: m.sql for m in g.nodes[0].measures}
    assert measures == {"a": "SUM(from_agg_params)", "b": "SUM(from_type_params)", "c": "SUM(c)"}


def test_legacy_measure_reference_and_missing_measure():
    models = [
        sm(
            "orders",
            [{"name": "order", "type": "primary", "expr": "order_id"}],
            measures=[{"name": "order_total", "agg": "sum", "expr": "amount"}],
        )
    ]
    metrics = [
        {"name": "revenue", "type": "simple", "type_params": {"measure": {"name": "order_total"}}},
        {"name": "ghost", "type": "simple", "type_params": {"measure": {"name": "nope"}}},
    ]
    g = build(models, metrics)
    assert [(m.name, m.sql) for m in g.nodes[0].measures] == [("revenue", "SUM(amount)")]
    assert ("ghost", "simple", "measure 'nope' がどの semantic model にもない") in g.report.skipped_metrics


def test_measure_level_filter_in_legacy_input_is_skipped():
    models = [
        sm(
            "orders",
            [{"name": "order", "type": "primary", "expr": "order_id"}],
            measures=[{"name": "order_total", "agg": "sum", "expr": "amount"}],
        )
    ]
    metrics = [
        {
            "name": "paid_revenue",
            "type": "simple",
            "type_params": {"measure": {"name": "order_total", "filter": {"where_filters": [{"where_sql_template": "x"}]}}},
        }
    ]
    g = build(models, metrics)
    assert g.nodes[0].measures == []
    assert g.report.skipped_metrics[0][0] == "paid_revenue"


def test_private_metric_is_skipped():
    g = build([ORDERS], [simple("hidden", "orders", "sum", expr="amount", type_params={"is_private": True})])
    assert g.nodes[0].measures == []


# --- ref() rule -----------------------------------------------------------------------------------------


def test_ref_name_rule():
    models = [
        sm("a", [{"name": "a", "type": "primary", "expr": "a_id"}]),
        sm("b", [{"name": "b", "type": "primary", "expr": "b_id"}], alias="b_v2", meta={"gen_graph": {"ref": "dim_b"}}),
        sm("c", [{"name": "c", "type": "primary", "expr": "c_id"}], alias="c_physical"),
    ]
    refs = {n.alias: n.ref_name for n in build(models).nodes}
    assert refs == {"a": "a", "b": "dim_b", "c": "c_physical"}


# --- keys, edges, properties -------------------------------------------------------------------------------


def test_unique_entity_becomes_key_when_no_primary_and_keyless_model_is_skipped():
    models = [
        sm("u", [{"name": "u", "type": "unique", "expr": "u_id"}]),
        sm("nokey", [{"name": "x", "type": "foreign", "expr": "x_id"}]),
    ]
    g = build(models)
    assert [(n.alias, n.key) for n in g.nodes] == [("u", "u_id")]
    assert any("nokey" in s for s in g.report.skipped_models)


def test_edge_direction_is_many_to_one_from_the_fact():
    models = [
        ORDERS,
        sm(
            "lines",
            [
                {"name": "line", "type": "primary", "expr": "line_id"},
                {"name": "order", "type": "foreign", "expr": "order_fk"},
            ],
        ),
    ]
    sql = render_sql(build(models))
    assert (
        "  {{ ref('lines') }} AS lines_to_orders\n"
        "    KEY (line_id)\n"
        "    SOURCE KEY (line_id) REFERENCES lines (line_id)\n"
        "    DESTINATION KEY (order_fk) REFERENCES orders (order_id)\n"
        "    LABEL lines_to_orders NO PROPERTIES\n"
    ) in sql


def test_no_edges_omits_edge_tables():
    sql = render_sql(build([ORDERS]))
    assert "EDGE TABLES" not in sql
    assert sql.endswith(")\n")


def test_multiple_roots_warn_about_start_node():
    g = build([ORDERS, sm("members", [{"name": "member", "type": "primary", "expr": "member_id"}])])
    assert g.report.roots == ["members", "orders"]
    assert any("start_node" in w for w in g.report.warnings)


def test_two_paths_from_a_root_to_the_same_node_warn():
    # lines -> orders -> dates と lines -> dates: 根 lines から dates に2通りでたどり着く
    models = [
        sm(
            "orders",
            [
                {"name": "order", "type": "primary", "expr": "order_id"},
                {"name": "date", "type": "foreign", "expr": "order_date"},
            ],
        ),
        sm(
            "lines",
            [
                {"name": "line", "type": "primary", "expr": "line_id"},
                {"name": "order", "type": "foreign", "expr": "order_id"},
                {"name": "date", "type": "foreign", "expr": "order_date"},
            ],
        ),
        sm("dates", [{"name": "date", "type": "primary", "expr": "date_day"}]),
    ]
    g = build(models)
    assert g.report.roots == ["lines"]
    warnings = [w for w in g.report.warnings if "複数の経路" in w]
    assert len(warnings) == 1
    assert "根 lines から dates" in warnings[0]
    assert "lines_to_dates, orders_to_dates" in warnings[0]


def test_two_roots_sharing_a_node_do_not_warn_about_paths():
    # lines -> orders と returns -> orders: orders の入次数は 2 だが、どちらの根から見ても経路は1つ
    models = [
        ORDERS,
        sm(
            "lines",
            [{"name": "line", "type": "primary", "expr": "line_id"}, {"name": "order", "type": "foreign", "expr": "order_id"}],
        ),
        sm(
            "returns",
            [{"name": "ret", "type": "primary", "expr": "return_id"}, {"name": "order", "type": "foreign", "expr": "order_id"}],
        ),
    ]
    g = build(models)
    assert g.report.roots == ["lines", "returns"]
    assert not any("複数の経路" in w for w in g.report.warnings)


def test_dimension_expr_becomes_derived_property_and_entity_dimension_dedupe():
    models = [
        sm(
            "d",
            [{"name": "day", "type": "primary", "expr": "date_day"}],
            dimensions=[
                {"name": "date_day", "type": "time", "expr": "date_day", "description": "日付"},
                {"name": "ym", "type": "categorical", "expr": "FORMAT_DATE('%Y-%m', date_day)"},
            ],
        )
    ]
    props = [(p.sql, p.description) for p in build(models).nodes[0].properties]
    assert props == [("date_day", "日付"), ("FORMAT_DATE('%Y-%m', date_day) AS ym", None)]


def test_conflicting_property_names_fail():
    models = [
        sm(
            "d",
            [{"name": "day", "type": "primary", "expr": "date_day"}],
            dimensions=[{"name": "date_day", "type": "time", "expr": "CAST(ts AS DATE)"}],
        )
    ]
    with pytest.raises(GenGraphError):
        build(models)


def test_metric_named_like_a_dimension_fails():
    models = [
        sm(
            "orders",
            [{"name": "order", "type": "primary", "expr": "order_id"}],
            dimensions=[{"name": "status", "type": "categorical"}],
        )
    ]
    with pytest.raises(GenGraphError):
        build(models, [simple("status", "orders", "count", expr="status")])


def test_metric_named_like_its_column_is_not_added_as_property_and_warns():
    g = build([ORDERS], [simple("amount", "orders", "sum")])
    node = g.nodes[0]
    assert [p.name for p in node.properties] == ["order_id"]
    assert [m.sql for m in node.measures] == ["SUM(amount)"]
    assert any("'amount'" in w for w in g.report.warnings)


def test_unknown_include_name_fails():
    with pytest.raises(GenGraphError):
        build([ORDERS], include=["nope"])


def test_sql_string_escapes_quotes_and_jinja():
    assert sql_string('a "b"\n') == '"a \\"b\\"\\n"'
    assert sql_string("x {{ y }}") == '"{% raw %}x {{ y }}{% endraw %}"'
