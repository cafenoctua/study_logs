import datetime as dt
import json
import re
from decimal import Decimal
from pathlib import Path

import pytest

from dbt_gcp_eval import cli
from dbt_gcp_eval.scoring import ATTEMPTS_TABLE, Attempt, Scorer
from fakes import FakeWarehouse

DDL = (Path(__file__).resolve().parents[1] / "ddl" / "attempts.sql").read_text(encoding="utf-8")
DDL_COLUMNS = re.findall(r"^  (\w+) (?:STRING|INT64|BOOL|TIMESTAMP|ARRAY<STRING>)", DDL, flags=re.M)

K1_COLS = ["order_date", "category", "sales_amount"]
K1_ROWS = [(dt.date(2020, 12, 1), "Apparel", Decimal("100.50")), (dt.date(2020, 12, 2), "Bags", Decimal("3"))]
ANSWER_SQL = "SELECT order_date, category, SUM(amount) AS sales_amount\nFROM `${PROJECT_ID}.c1_star.fct_sales` f\nJOIN `${PROJECT_ID}.c1_star.dim_product` p USING (product_id)\nGROUP BY 1, 2"


def warehouse(answer_rows=K1_ROWS):
    wh = FakeWarehouse("test-proj")
    wh.on("truth.truth_k1", K1_COLS, K1_ROWS)
    wh.on("c1_star.fct_sales", K1_COLS, answer_rows, job_id="job-1", bytes_processed=1234, bytes_billed=10485760, slot_ms=50)
    return wh


def test_row_matches_ddl_columns():
    row = Scorer(warehouse()).score(Attempt("C0", "K1", 1, "n/a", "human", ANSWER_SQL))
    assert list(row) == DDL_COLUMNS


def test_score_correct_answer():
    wh = warehouse()
    row = Scorer(wh, run_id="r1").score(Attempt("c0", "k1", 1, "n/a", "human", ANSWER_SQL, "answers/human/C0/K1.sql"))
    assert row["attempt_key"] == "C0/K1/human/n/a/1"
    assert row["correct"] is True and row["reason"] == "ok"
    assert (row["join_count"], row["line_count"], row["cte_count"]) == (1, 4, 0)
    assert (row["bytes_processed"], row["bytes_billed"], row["slot_ms"], row["job_id"]) == (1234, 10485760, 50, "job-1")
    assert row["result_row_count"] == 2 and len(row["result_hash"]) == 64
    assert row["sql_text"] == ANSWER_SQL  # 置き換える前のまま残す
    assert "`test-proj.c1_star.fct_sales`" in wh.queries[-1]  # 流すときは置き換える
    assert wh.queries[0] == "SELECT * FROM `test-proj.truth.truth_k1`"


def test_wrong_answer_records_reason():
    row = Scorer(warehouse(answer_rows=[K1_ROWS[0]])).score(Attempt("C1", "K1", 2, "n/a", "human", ANSWER_SQL))
    assert row["correct"] is False and "答えにないキー" in row["reason"]


def test_query_error_is_recorded_as_wrong():
    wh = FakeWarehouse().on("truth.truth_k1", K1_COLS, K1_ROWS).fail("broken", "Syntax error: Unexpected keyword")
    row = Scorer(wh).score(Attempt("C0", "K1", 1, "kc_off", "gemini", "SELECT broken FROM"))
    assert row["correct"] is False
    assert row["reason"] == "クエリが失敗した" and "Syntax error" in row["error"]
    assert row["bytes_processed"] is None


def test_empty_sql_is_wrong_without_running():
    wh = FakeWarehouse()
    row = Scorer(wh).score(Attempt("C2", "R1", 1, "kc_on", "gemini", ""))
    assert row["correct"] is False and row["reason"] == "SQL がない"
    assert wh.queries == []


def test_truth_is_fetched_once():
    wh = warehouse()
    s = Scorer(wh)
    for trial in (1, 2, 3):
        s.score(Attempt("C0", "K1", trial, "n/a", "human", ANSWER_SQL))
    assert sum("truth_k1" in q for q in wh.queries) == 1


@pytest.mark.parametrize(
    "args",
    [
        ("C9", "K1", 1, "n/a", "human"),
        ("C0", "Z9", 1, "n/a", "human"),
        ("C0", "K1", 0, "n/a", "human"),
        ("C0", "K1", 1, "n/a", "gemini"),
        ("C0", "K1", 1, "kc_off", "human"),
        ("C0", "K1", 1, "a", "gemini"),
        ("C0", "K1", 1, "n/a", "robot"),
    ],
)
def test_invalid_attempts(args):
    with pytest.raises(ValueError):
        Attempt(*args, "SELECT 1")


def test_record_writes_one_row():
    wh = warehouse()
    Scorer(wh).record(Attempt("C0", "K1", 1, "n/a", "mf", ANSWER_SQL))
    assert len(wh.inserted[ATTEMPTS_TABLE]) == 1
    assert wh.inserted[ATTEMPTS_TABLE][0]["answerer"] == "mf"


# --- CLI ------------------------------------------------------------------------


def run_cli(argv, wh):
    return cli.main(argv, warehouse_factory=lambda args: wh)


def test_cli_score_sql_file_writes_row(tmp_path, capsys):
    f = tmp_path / "K1.sql"
    f.write_text(ANSWER_SQL, encoding="utf-8")
    wh = warehouse()
    code = run_cli(
        ["score", "--project", "test-proj", "--config", "C0", "--question", "k1", "--answerer", "human", "--sql-file", str(f)],
        wh,
    )
    assert code == 0
    rows = wh.inserted[ATTEMPTS_TABLE]
    assert len(rows) == 1 and rows[0]["correct"] is True and rows[0]["source_path"] == str(f)
    # 本物の harness.yaml の C0 の公開層に fct_sales はないので、正しいが「混入」として出る
    out = capsys.readouterr().out
    assert out.startswith("MIX C0/K1/human/n/a/1") and "fct_sales" in out
    assert rows[0]["contaminated"] is True


def test_cli_no_write_and_json(capsys):
    wh = warehouse()
    code = run_cli(
        ["score", "--project", "test-proj", "--config", "C3", "--question", "K1", "--answerer", "gemini",
         "--stage", "kc_on", "--trial", "3", "--sql", ANSWER_SQL, "--no-write", "--json"],
        wh,
    )
    assert code == 0 and wh.inserted == {}
    out = json.loads(capsys.readouterr().out)
    assert out["attempt_key"] == "C3/K1/gemini/kc_on/3" and out["correct"] is True


def test_cli_gemini_requires_stage(capsys):
    code = run_cli(["score", "--project", "p", "--config", "C0", "--question", "K1", "--answerer", "gemini", "--sql", "SELECT 1"], warehouse())
    assert code == 2 and "gemini の段階は kc_off か kc_on" in capsys.readouterr().err


def test_cli_requires_project(monkeypatch, capsys):
    monkeypatch.delenv("PROJECT_ID", raising=False)
    code = run_cli(["init"], FakeWarehouse())
    assert code == 2


def test_cli_init_runs_ddl():
    wh = FakeWarehouse("test-proj").on("CREATE TABLE IF NOT EXISTS").on("CREATE OR REPLACE VIEW")
    assert run_cli(["init", "--project", "test-proj"], wh) == 0
    assert "`test-proj.eval.attempts`" in wh.queries[0]
    assert "ADD COLUMN IF NOT EXISTS contaminated BOOL" in wh.queries[0]  # 前からあるテーブルにも列を足す
    assert "`test-proj.eval.accuracy`" in wh.queries[1] and "contaminated IS NOT TRUE" in wh.queries[1]


def test_cli_score_human_walks_answer_dir(tmp_path, capsys):
    (tmp_path / "C0").mkdir()
    (tmp_path / "C0" / "K1.sql").write_text(ANSWER_SQL, encoding="utf-8")
    (tmp_path / "C1").mkdir()
    (tmp_path / "C1" / "K1.sql").write_text(ANSWER_SQL, encoding="utf-8")
    (tmp_path / "C1" / "notes.txt").write_text("ignored", encoding="utf-8")
    wh = warehouse()
    assert run_cli(["score-human", "--project", "test-proj", "--answers-dir", str(tmp_path)], wh) == 0
    keys = [r["attempt_key"] for r in wh.inserted[ATTEMPTS_TABLE]]
    assert keys == ["C0/K1/human/n/a/1", "C1/K1/human/n/a/1"]

    wh2 = warehouse()
    run_cli(["score-human", "--project", "test-proj", "--answers-dir", str(tmp_path), "--config", "C1"], wh2)
    assert [r["config"] for r in wh2.inserted[ATTEMPTS_TABLE]] == ["C1"]


def test_cli_score_human_empty_dir(tmp_path, capsys):
    assert run_cli(["score-human", "--project", "p", "--answers-dir", str(tmp_path)], FakeWarehouse()) == 1
