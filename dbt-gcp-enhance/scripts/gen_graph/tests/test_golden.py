"""Golden-file tests. Regenerate with: UPDATE_GOLDEN=1 uv run pytest"""

import os
from pathlib import Path

import pytest

from gen_graph.graph import build_graph
from gen_graph.manifest import load_manifest
from gen_graph.render import render_report, render_sql

HERE = Path(__file__).parent
FIXTURES = HERE / "fixtures"
GOLDEN = HERE / "golden"


def assert_golden(name: str, actual: str) -> None:
    path = GOLDEN / name
    if os.environ.get("UPDATE_GOLDEN"):
        path.write_text(actual, encoding="utf-8")
    assert path.exists(), f"golden がない: {path}（UPDATE_GOLDEN=1 で作る）"
    assert actual == path.read_text(encoding="utf-8")


def generate(fixture: str, graph_name: str, include=None):
    graph = build_graph(load_manifest(FIXTURES / fixture), graph_name, include)
    return render_sql(graph), render_report(graph.report)


def test_full_star_new_spec():
    sql, report = generate("star_fusion.json", "c1_graph")
    assert_golden("c1_graph.sql", sql)
    assert_golden("c1_graph.report.txt", report)


def test_legacy_spec_produces_the_same_sql():
    # The two fixtures describe the same star in the two manifest shapes.
    sql, report = generate("star_legacy.json", "c1_graph")
    assert sql == (GOLDEN / "c1_graph.sql").read_text(encoding="utf-8")
    assert "manifest の形: legacy" in report


def test_include_filter():
    sql, report = generate("star_fusion.json", "c1_subset", ["fct_orders", "dim_members"])
    assert_golden("c1_subset.sql", sql)
    assert "fct_orders.date: 参照先ノードがない（dim_date はグラフの対象外）" in report


@pytest.mark.parametrize("fixture", ["star_fusion.json", "star_legacy.json"])
def test_skipped_metrics_are_reported(fixture):
    _, report = generate(fixture, "c1_graph")
    for line in [
        "return_rate (ratio): ratio は Measures に生成しない",
        "net_revenue (derived): derived は Measures に生成しない",
        "revenue_mtd (cumulative): cumulative は Measures に生成しない",
        "member_purchase_conversion (conversion): conversion は Measures に生成しない",
        "median_unit_price (simple): median は BigQuery Measures の集計関数にない",
        "completed_order_count (simple): filter 付き",
        "points_balance (simple): non_additive_dimension 付き",
    ]:
        assert line in report
