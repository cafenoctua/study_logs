import datetime as dt
from decimal import Decimal

import pytest
import yaml

from dbt_gcp_eval import cli
from dbt_gcp_eval.contamination import AllowedSet, check, load_allowed, referenced_objects, strip_comments
from dbt_gcp_eval.gemini import DEFAULT_HARNESS_PATH
from dbt_gcp_eval.scoring import ATTEMPTS_TABLE, Attempt, Scorer, summarize
from fakes import FakeWarehouse

P = "test-proj"
C0 = AllowedSet(tables=frozenset({f"{P}.c1_star.fct_order_lines", f"{P}.c1_star.dim_product"}))
C1 = AllowedSet(
    tables=frozenset({f"{P}.c1_star.fct_order_lines", f"{P}.c1_star.dim_product"}),
    property_graphs=frozenset({f"{P}.c1_star.sales_graph"}),
    measures=True,
)
C2 = AllowedSet(tables=frozenset({f"{P}.c2_graph.v_product_history"}), property_graphs=frozenset({f"{P}.c2_graph.vault_graph"}))

STAR_SQL = """
WITH lines AS (
  SELECT f.order_id, p.category, f.line_amount
  FROM `test-proj.c1_star.fct_order_lines` AS f
  JOIN c1_star.dim_product p ON p.product_id = f.product_id
)
SELECT category, SUM(line_amount) AS sales_amount FROM lines GROUP BY category
"""
GRAPH_SQL = """
SELECT category, SUM(amount) AS sales_amount
FROM GRAPH_TABLE(
  c1_star.sales_graph
  MATCH (o:OrderLine)-[:OF_PRODUCT]->(p:Product)
  COLUMNS (p.category AS category, o.line_amount AS amount)
)
GROUP BY category
"""


# --- 参照の抽出 -------------------------------------------------------------------


def test_strip_comments_keeps_backticks_and_drops_strings():
    sql = "SELECT 'FROM src.events' AS s, \"x\" -- FROM truth.truth_k1\nFROM `p.ds.t` # eval.attempts\n/* raw_vault.hub */"
    out = strip_comments(sql)
    assert "src.events" not in out and "truth" not in out and "eval" not in out and "raw_vault" not in out
    assert "`p.ds.t`" in out


def test_referenced_objects_sqlglot_path():
    tables, graphs, features = referenced_objects(STAR_SQL, P)
    assert tables == {f"{P}.c1_star.fct_order_lines", f"{P}.c1_star.dim_product"}  # CTE の lines は除く
    assert graphs == set() and features == set()


def test_referenced_objects_graph_table_uses_regex():
    tables, graphs, features = referenced_objects(GRAPH_SQL, P)
    assert graphs == {f"{P}.c1_star.sales_graph"}
    assert tables == set() and features == {"GRAPH_TABLE"}


def test_regex_fallback_finds_tables_next_to_graph_table():
    sql = GRAPH_SQL.replace("GROUP BY category", "") + " UNION ALL SELECT category, 0 FROM `test-proj.raw_vault.hub_product`"
    tables, graphs, _ = referenced_objects(sql, P)
    assert f"{P}.raw_vault.hub_product" in tables and graphs == {f"{P}.c1_star.sales_graph"}


@pytest.mark.parametrize(
    "ref",
    ["`test-proj.raw_vault.sat_product`", "`test-proj`.`raw_vault`.`sat_product`", "test-proj.raw_vault.sat_product", "raw_vault.sat_product"],
)
def test_name_styles(ref):
    tables, _, _ = referenced_objects(f"SELECT * FROM {ref}", P)
    assert tables == {f"{P}.raw_vault.sat_product"}


def test_implicit_unnest_alias_is_not_a_table():
    sql = "SELECT i.sku FROM `test-proj.c1_star.fct_order_lines` o, o.items i JOIN o.tags t ON TRUE"
    tables, _, _ = referenced_objects(sql, P)
    assert tables == {f"{P}.c1_star.fct_order_lines"}


def test_array_agg_is_not_measure():
    _, _, features = referenced_objects("SELECT ARRAY_AGG(x), STRING_AGG(y) FROM c1_star.dim_product", P)
    assert features == set()


# --- 判定 -------------------------------------------------------------------------


def test_clean_answers_are_not_contaminated():
    assert check(STAR_SQL, C0, P).contaminated is False
    assert check(STAR_SQL, C1, P).contaminated is False
    assert check(GRAPH_SQL, C1, P).contaminated is False
    assert check("", C0, P).contaminated is False


@pytest.mark.parametrize(
    "sql, allowed, expected",
    [
        (GRAPH_SQL, C0, ["graph:test-proj.c1_star.sales_graph", "feature:GRAPH_TABLE"]),  # C0 で Graph
        ("SELECT * FROM GRAPH_EXPAND('c1_star.sales_graph')", C0, ["graph:test-proj.c1_star.sales_graph", "feature:GRAPH_EXPAND"]),
        ("SELECT category, AGG(sales) FROM c1_star.fct_order_lines GROUP BY 1", C0, ["feature:AGG"]),
        ("SELECT MEASURE(sales) FROM c2_graph.v_product_history", C2, ["feature:MEASURE"]),  # C2 は Measures なし
        ("SELECT * FROM `test-proj.c1_star.stg_orders`", C1, ["table:test-proj.c1_star.stg_orders"]),
        ("SELECT * FROM raw_vault.hub_order", C1, ["table:test-proj.raw_vault.hub_order"]),
        ("SELECT * FROM src.ga4_events", C0, ["table:test-proj.src.ga4_events"]),
        ("SELECT * FROM `test-proj.truth.truth_k1`", C0, ["table:test-proj.truth.truth_k1"]),
        ("SELECT * FROM eval.attempts", C0, ["table:test-proj.eval.attempts"]),
        ("SELECT * FROM c3_mart.fct_order_lines", C1, ["table:test-proj.c3_mart.fct_order_lines"]),  # ほかの構成
        ("SELECT * FROM `other-proj.c1_star.fct_order_lines`", C0, ["table:other-proj.c1_star.fct_order_lines"]),
        ("SELECT * FROM `test-proj.c1_star.INFORMATION_SCHEMA.TABLES`", C0, ["table:test-proj.c1_star.information_schema.tables"]),
        ("SELECT * FROM GRAPH_TABLE(c2_graph.vault_graph MATCH (n) COLUMNS (n.id AS id))", C1,
         ["graph:test-proj.c2_graph.vault_graph"]),
    ],
)
def test_contaminated(sql, allowed, expected):
    result = check(sql, allowed, P)
    assert result.contaminated is True
    assert list(result.refs) == expected


def test_undefined_layer_cannot_be_judged():
    assert check("SELECT * FROM truth.truth_k1", AllowedSet(), P).contaminated is None
    assert check("SELECT * FROM truth.truth_k1", None, P).contaminated is None


def test_load_allowed_from_harness(tmp_path):
    data = yaml.safe_load(DEFAULT_HARNESS_PATH.read_text(encoding="utf-8"))
    data["configs"]["C1"] = {"tables": ["c1_star.fct_order_lines"], "property_graphs": ["c1_star.sales_graph"], "measures": True}
    data["configs"]["C0"] = {"tables": [], "property_graphs": []}
    path = tmp_path / "harness.yaml"
    path.write_text(yaml.safe_dump(data, allow_unicode=True), encoding="utf-8")
    allowed = load_allowed(path, project=P)
    assert allowed["C1"] == AllowedSet(frozenset({f"{P}.c1_star.fct_order_lines"}), frozenset({f"{P}.c1_star.sales_graph"}), True)
    assert not allowed["C0"].defined
    repo = load_allowed(project=P)
    assert set(repo) == {"C0", "C1", "C2", "C3", "C4"}
    assert repo["C1"].measures and repo["C2"].measures and repo["C3"].measures and repo["C4"].measures
    assert not repo["C0"].measures
    assert all(repo[n].defined for n in ("C0", "C1", "C2", "C3", "C4"))


# --- 採点と集計 -------------------------------------------------------------------

K1_COLS = ["order_date", "category", "sales_amount"]
K1_ROWS = [(dt.date(2020, 12, 1), "Apparel", Decimal("100.50"))]


def scorer(**kw):
    wh = FakeWarehouse(P)
    wh.on("truth.truth_k1", K1_COLS, K1_ROWS)
    wh.on("FROM `test-proj.", K1_COLS, K1_ROWS)  # どの回答 SQL も正解の結果を返す
    return Scorer(wh, allowed={"C0": C0, "C1": C1}, **kw), wh


def test_scorer_records_contamination_separately_from_correctness():
    s, _ = scorer()
    sql = "SELECT * FROM `${PROJECT_ID}.truth.truth_k1`"  # 人の回答も ${PROJECT_ID} を置き換えて調べる
    row = s.score(Attempt("C0", "K1", 1, "n/a", "human", sql))
    assert row["correct"] is True  # 結果は合っていても
    assert row["contaminated"] is True and row["contamination_refs"] == ["table:test-proj.truth.truth_k1"]

    clean = s.score(Attempt("C0", "K1", 1, "kc_off", "gemini", "SELECT * FROM `${PROJECT_ID}.c1_star.fct_order_lines`"))
    assert clean["contaminated"] is False and clean["contamination_refs"] == []
    unknown = s.score(Attempt("C3", "K1", 1, "kc_off", "gemini", "SELECT * FROM `test-proj.c3_mart.x`"))
    assert unknown["contaminated"] is None


def test_summarize_excludes_contaminated():
    rows = [
        {"correct": True, "contaminated": False},
        {"correct": False, "contaminated": False},
        {"correct": True, "contaminated": True},
        {"correct": True, "contaminated": None},
    ]
    s = summarize(rows)
    assert (s["attempts"], s["contaminated"], s["contamination_unknown"], s["scored"], s["correct"]) == (4, 1, 1, 3, 2)
    assert s["accuracy"] == pytest.approx(2 / 3)
    assert summarize([])["accuracy"] is None


def test_cli_score_human_reports_contamination(tmp_path, capsys):
    harness = yaml.safe_load(DEFAULT_HARNESS_PATH.read_text(encoding="utf-8"))
    harness["configs"]["C0"] = {"tables": ["c1_star.fct_order_lines"]}
    hpath = tmp_path / "harness.yaml"
    hpath.write_text(yaml.safe_dump(harness, allow_unicode=True), encoding="utf-8")
    answers = tmp_path / "answers"
    (answers / "C0").mkdir(parents=True)
    (answers / "C0" / "K1.sql").write_text("SELECT * FROM `${PROJECT_ID}.c1_star.fct_order_lines`", encoding="utf-8")
    (answers / "C0" / "K2.sql").write_text("SELECT * FROM `${PROJECT_ID}.c1_star.stg_orders`", encoding="utf-8")
    wh = FakeWarehouse(P)
    K2_COLS, K2_ROWS = ["category", "viewers", "purchasers", "cvr"], [("Apparel", 10, 5, 0.5)]
    wh.on("truth.truth_k1", K1_COLS, K1_ROWS).on("truth.truth_k2", K2_COLS, K2_ROWS)
    wh.on("fct_order_lines", K1_COLS, K1_ROWS).on("stg_orders", K2_COLS, K2_ROWS)
    code = cli.main(
        ["score-human", "--project", P, "--answers-dir", str(answers), "--harness", str(hpath)],
        warehouse_factory=lambda args: wh,
    )
    assert code == 0
    rows = {r["question_id"]: r for r in wh.inserted[ATTEMPTS_TABLE]}
    assert rows["K1"]["contaminated"] is False and rows["K2"]["contaminated"] is True
    out = capsys.readouterr().out
    assert "MIX C0/K2/human/n/a/1" in out and "混入: table:test-proj.c1_star.stg_orders" in out
    assert "正解 1 / 1（正答率 100.0%。混入 1 件は除外" in out


def test_cli_accuracy_reads_view(capsys):
    cols = ["config", "question_id", "answerer", "context_stage", "attempts", "contaminated", "contamination_unknown", "scored", "correct", "accuracy"]
    wh = FakeWarehouse(P).on("eval.accuracy", cols, [("C1", "K1", "gemini", "kc_on", 3, 1, 0, 2, 1, 0.5)])
    assert cli.main(["accuracy", "--project", P], warehouse_factory=lambda args: wh) == 0
    assert "`test-proj.eval.accuracy`" in wh.queries[0]
    assert "50.0%" in capsys.readouterr().out
