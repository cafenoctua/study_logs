import datetime as dt
from decimal import Decimal

import pytest

from dbt_gcp_eval.compare import ResultTable, SpecError, compare, result_hash, values_match
from dbt_gcp_eval.spec import QuestionSpec, Tolerance, load_specs

SPECS = load_specs()


def T(columns, rows):
    return ResultTable.of(columns, rows)


K1_TRUTH = T(
    ["order_date", "category", "sales_amount"],
    [
        (dt.date(2020, 12, 1), "Apparel", Decimal("100.50")),
        (dt.date(2020, 12, 1), "Bags", Decimal("20.00")),
        (dt.date(2020, 12, 2), "Apparel", Decimal("7.25")),
    ],
)


# --- 決めごとのファイル -------------------------------------------------------


def test_spec_covers_all_questions():
    assert set(SPECS.questions) == {"K1", "K2", "G1", "G2", "T1", "T2", "R1", "R2", "X1", "X2", "X3", "X4", "X5", "D1", "D2", "D3", "D4", "F1", "F2", "F3", "F4", "F5", "F6", "H1", "H2", "H3", "H4", "H5", "H6", "P1", "P2", "P3", "N1", "N2", "N3", "N4", "N5", "N6", "N7", "N8", "N9", "N10", "N11", "N12"}
    assert SPECS.get("k1").truth_table == "truth_k1"
    assert SPECS.get("K1").tolerance_for("sales_amount") == Tolerance(abs=0.01)
    assert SPECS.get("R2").ordered and SPECS.get("R2").tie_column == "persons"


# --- 並び順・列順 ---------------------------------------------------------------


def test_row_order_and_column_order_do_not_matter():
    answer = T(
        ["SALES_AMOUNT", "Category", "order_date", "extra"],
        [
            (7.25, "Apparel", dt.date(2020, 12, 2), 1),
            (100.5, "Apparel", dt.date(2020, 12, 1), 1),
            (20, "Bags", dt.date(2020, 12, 1), 1),
        ],
    )
    assert compare(SPECS.get("K1"), answer, K1_TRUTH).correct


def test_date_key_as_string_matches():
    answer = T(
        ["order_date", "category", "sales_amount"],
        [("2020-12-01", "Apparel", 100.5), ("2020-12-01", "Bags", 20), ("2020-12-02", "Apparel", 7.25)],
    )
    assert compare(SPECS.get("K1"), answer, K1_TRUTH).correct


# --- 許容誤差 -------------------------------------------------------------------


def test_within_tolerance_is_correct():
    answer = T(
        ["order_date", "category", "sales_amount"],
        [(dt.date(2020, 12, 1), "Apparel", 100.505), (dt.date(2020, 12, 1), "Bags", 19.99), (dt.date(2020, 12, 2), "Apparel", 7.25)],
    )
    assert compare(SPECS.get("K1"), answer, K1_TRUTH).correct


def test_outside_tolerance_is_wrong_with_reason():
    answer = T(
        ["order_date", "category", "sales_amount"],
        [(dt.date(2020, 12, 1), "Apparel", 100.52), (dt.date(2020, 12, 1), "Bags", 20), (dt.date(2020, 12, 2), "Apparel", 7.25)],
    )
    r = compare(SPECS.get("K1"), answer, K1_TRUTH)
    assert not r.correct
    assert "(2020-12-01, Apparel) sales_amount" in r.reason
    assert "100.52" in r.reason and "100.5" in r.reason


def test_relative_tolerance():
    tol = Tolerance(abs=0.0, rel=0.01)
    assert values_match(101, 100, tol)
    assert not values_match(102, 100, tol)


def test_cvr_rounded_to_4_digits_passes():
    truth = T(["category", "viewers", "purchasers", "cvr"], [("Apparel", 3, 1, Decimal("0.333333"))])
    ok = T(["category", "cvr"], [("Apparel", 0.3333)])
    pct = T(["category", "cvr"], [("Apparel", 33.33)])
    assert compare(SPECS.get("K2"), ok, truth).correct
    assert not compare(SPECS.get("K2"), pct, truth).correct


# --- 行の過不足 -----------------------------------------------------------------


def test_missing_and_extra_keys():
    answer = T(
        ["order_date", "category", "sales_amount"],
        [(dt.date(2020, 12, 1), "Apparel", 100.5), (dt.date(2020, 12, 1), "Bags", 20), (dt.date(2020, 12, 3), "Apparel", 1)],
    )
    r = compare(SPECS.get("K1"), answer, K1_TRUTH)
    assert not r.correct
    assert "答えにないキー 1 件: (2020-12-02, Apparel)" in r.reason
    assert "正解にないキー 1 件: (2020-12-03, Apparel)" in r.reason


def test_duplicate_keys_in_answer_are_wrong():
    answer = T(
        ["order_date", "category", "sales_amount"],
        [(dt.date(2020, 12, 1), "Apparel", 50), (dt.date(2020, 12, 1), "Apparel", 50.5), (dt.date(2020, 12, 1), "Bags", 20)],
    )
    r = compare(SPECS.get("K1"), answer, K1_TRUTH)
    assert not r.correct and "重複" in r.reason


def test_missing_value_column():
    answer = T(["order_date", "category", "revenue"], [(dt.date(2020, 12, 1), "Apparel", 100.5)])
    r = compare(SPECS.get("K1"), answer, K1_TRUTH)
    assert not r.correct and r.reason == "答えに列がない: sales_amount"


def test_alias_column_name():
    spec = QuestionSpec(
        "K1", "truth_k1", ("order_date", "category"), ("sales_amount",), aliases={"sales_amount": ("revenue",)}
    )
    answer = T(["order_date", "category", "revenue"], [r for r in K1_TRUTH.rows])
    assert compare(spec, answer, K1_TRUTH).correct


def test_duplicate_column_names_in_answer():
    answer = T(["category", "CATEGORY", "order_date", "sales_amount"], [])
    r = compare(SPECS.get("K1"), answer, K1_TRUTH)
    assert not r.correct and "列名が重複" in r.reason


# --- NULL -----------------------------------------------------------------------


def test_null_matches_only_null():
    truth = T(["category", "sales_amount"], [(None, Decimal("5")), ("Bags", None)])
    assert compare(SPECS.get("T1"), T(["category", "sales_amount"], [(None, 5), ("Bags", None)]), truth).correct
    r = compare(SPECS.get("T1"), T(["category", "sales_amount"], [(None, 5), ("Bags", 0)]), truth)
    assert not r.correct and "答え 0 / 正解 NULL" in r.reason
    r = compare(SPECS.get("T1"), T(["category", "sales_amount"], [("", 5), ("Bags", None)]), truth)
    assert not r.correct and "(NULL)" in r.reason


# --- optional の列 ---------------------------------------------------------------


G1_TRUTH = T(
    ["member_rank", "gross_sales", "refund_amount", "net_sales", "orders", "persons"],
    [("gold", Decimal("100"), Decimal("10"), Decimal("90"), 3, 2), ("non_member", Decimal("50"), Decimal("0"), Decimal("50"), 4, 0)],
)


def test_optional_columns_checked_only_when_present():
    only_net = T(["member_rank", "net_sales"], [("gold", 90), ("non_member", 50)])
    assert compare(SPECS.get("G1"), only_net, G1_TRUTH).correct
    wrong_gross = T(["member_rank", "net_sales", "gross_sales"], [("gold", 90), ("non_member", 50)])
    wrong_gross = T(wrong_gross.columns, [("gold", 90, 120), ("non_member", 50, 50)])
    r = compare(SPECS.get("G1"), wrong_gross, G1_TRUTH)
    assert not r.correct and "(gold) gross_sales" in r.reason


# --- 1行の答え -------------------------------------------------------------------


G2_TRUTH = T(
    ["orders", "items", "sales_amount", "avg_items_per_order", "avg_order_value"],
    [(10, 25, Decimal("1234.56"), Decimal("2.5"), Decimal("123.46"))],
)


def test_single_row_question():
    assert compare(SPECS.get("G2"), T(["avg_order_value", "avg_items_per_order"], [(123.456, 2.5)]), G2_TRUTH).correct
    r = compare(SPECS.get("G2"), T(["avg_order_value", "avg_items_per_order"], [(123.46, 2.5), (1, 1)]), G2_TRUTH)
    assert not r.correct and r.reason == "行数 答え 2 / 正解 1"
    r = compare(SPECS.get("G2"), T(["avg_order_value", "avg_items_per_order"], [(140.0, 2.5)]), G2_TRUTH)
    assert not r.correct and "avg_order_value" in r.reason


# --- 順位の問い（R2） ------------------------------------------------------------


R2_COLS = ["anchor_product_id", "anchor_product_name", "anchor_persons", "rank_no", "product_id", "product_name", "persons"]
R2_TRUTH = T(
    R2_COLS,
    [
        ("X", "x", 40, 1, "P1", "p1", 9),
        ("X", "x", 40, 2, "P2", "p2", 7),
        ("X", "x", 40, 3, "P3", "p3", 7),
        ("X", "x", 40, 4, "P4", "p4", 5),
        ("X", "x", 40, 5, "P5", "p5", 3),
    ],
)


def r2_answer(order, with_rank=True):
    rows = [("X", p, n) for p, n in order]
    if with_rank:
        return T(["anchor_product_id", "product_id", "persons", "rank_no"], [(*r, i + 1) for i, r in enumerate(rows)])
    return T(["anchor_product_id", "product_id", "persons"], rows)


def test_ranking_correct_order():
    order = [("P1", 9), ("P2", 7), ("P3", 7), ("P4", 5), ("P5", 3)]
    assert compare(SPECS.get("R2"), r2_answer(order), R2_TRUTH).correct


def test_ranking_ties_are_order_insensitive():
    order = [("P1", 9), ("P3", 7), ("P2", 7), ("P4", 5), ("P5", 3)]
    assert compare(SPECS.get("R2"), r2_answer(order), R2_TRUTH).correct
    assert compare(SPECS.get("R2"), r2_answer(order, with_rank=False), R2_TRUTH).correct


def test_ranking_wrong_order_is_wrong():
    order = [("P1", 9), ("P2", 7), ("P3", 7), ("P5", 5), ("P4", 3)]
    r = compare(SPECS.get("R2"), r2_answer(order), R2_TRUTH)
    assert not r.correct and "4位" in r.reason and "5位" in r.reason


def test_ranking_uses_rank_column_not_row_order():
    rows = [("X", "P5", 3, 5), ("X", "P1", 9, 1), ("X", "P4", 5, 4), ("X", "P2", 7, 2), ("X", "P3", 7, 3)]
    answer = T(["anchor_product_id", "product_id", "persons", "rank_no"], rows)
    assert compare(SPECS.get("R2"), answer, R2_TRUTH).correct


def test_ranking_wrong_anchor_or_count():
    order = [("P1", 9), ("P2", 7), ("P3", 7), ("P4", 5), ("P5", 3)]
    bad_anchor = T(["anchor_product_id", "product_id"], [("Y", p) for p, _ in order])
    assert not compare(SPECS.get("R2"), bad_anchor, R2_TRUTH).correct
    top4 = r2_answer(order[:4])
    r = compare(SPECS.get("R2"), top4, R2_TRUTH)
    assert not r.correct and r.reason == "行数 答え 4 / 正解 5"


# --- 正解の側の誤り --------------------------------------------------------------


def test_truth_missing_spec_column_raises():
    with pytest.raises(SpecError):
        compare(SPECS.get("K1"), K1_TRUTH, T(["order_date", "category"], []))


# --- ハッシュ ---------------------------------------------------------------------


def test_result_hash_ignores_row_and_column_order():
    a = T(["a", "B"], [(1, "x"), (2, "y")])
    b = T(["b", "A"], [("y", 2.0), ("x", Decimal("1.00"))])
    assert result_hash(a) == result_hash(b)
    assert result_hash(a) != result_hash(T(["a", "b"], [(1, "x"), (3, "y")]))
