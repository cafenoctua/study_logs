import json
from decimal import Decimal
from pathlib import Path

import pytest
import yaml

from dbt_gcp_eval import cli
from dbt_gcp_eval.gemini import (
    DEFAULT_HARNESS_PATH,
    build_request,
    extract_generated_sql,
    final_text,
    load_harness,
    load_prompts,
    run_loop,
)
from dbt_gcp_eval.scoring import ATTEMPTS_TABLE, Scorer
from dbt_gcp_eval.spec import QUESTION_IDS, load_specs
from fakes import FakeWarehouse

T1_COLS = ["category", "sales_amount"]
T1_ROWS = [("Apparel", Decimal("10.00")), ("Bags", Decimal("5.50"))]
GOOD_SQL = "SELECT category, SUM(line_amount) AS sales_amount FROM `test-proj.c1_star.fct_order_lines` GROUP BY 1"
BAD_SQL = "SELECT category, SUM(total_amount) AS sales_amount FROM `test-proj.c1_star.fct_orders` GROUP BY 1"


class FakeChatClient:
    """リクエストを記録し、問いの ID ごとに決めた応答を返す。"""

    def __init__(self, responses=None, error=None):
        self.requests = []
        self.responses = responses or {}
        self.error = error

    def chat(self, request, timeout):
        self.requests.append(request)
        if self.error:
            raise self.error
        text = request.messages[0].user_message.text
        for marker, msgs in self.responses.items():
            if marker in text:
                return msgs
        return []


def gemini_messages(*sqls, answer="カテゴリ別の売上です"):
    msgs = [{"system_message": {"text": {"parts": ["考え中"], "text_type": "THOUGHT"}}}]
    for sql in sqls:
        msgs.append({"system_message": {"data": {"generated_sql": sql}}})
        msgs.append({"system_message": {"data": {"result": {"data": [{"category": "Apparel"}]}}}})
    msgs.append({"system_message": {"text": {"parts": [answer], "text_type": "FINAL_RESPONSE"}}})
    return msgs


def write_harness(tmp_path, **overrides) -> Path:
    data = yaml.safe_load(DEFAULT_HARNESS_PATH.read_text(encoding="utf-8"))
    data["configs"]["C1"] = {
        "tables": ["c1_star.fct_order_lines", "c1_star.dim_product"],
        "property_graphs": ["c1_star.sales_graph"],
    }
    data["configs"]["C2"] = {"tables": ["c2_graph.v_product_history"], "property_graphs": ["c2_graph.vault_graph"]}
    data["questions"] = ["T1"]
    data["trials"] = 2
    data.update(overrides)
    path = tmp_path / "harness.yaml"
    path.write_text(yaml.safe_dump(data, allow_unicode=True), encoding="utf-8")
    return path


def warehouse(done_keys=()):
    wh = FakeWarehouse("test-proj")
    wh.on("FROM `test-proj.eval.attempts`", ["attempt_key"], [(k,) for k in done_keys])
    wh.on("truth.truth_t1", T1_COLS, T1_ROWS)
    wh.on("fct_order_lines", T1_COLS, T1_ROWS, job_id="j-good", bytes_processed=100)
    wh.on("fct_orders", T1_COLS, [("Apparel", Decimal("12.00")), ("Bags", Decimal("5.50"))], job_id="j-bad")
    return wh


# --- 設定ファイル -----------------------------------------------------------------


def test_prompts_cover_all_questions_and_spec_columns():
    prompts = load_prompts()
    specs = load_specs()
    assert set(prompts) == set(QUESTION_IDS)
    for qid, p in prompts.items():
        spec = specs.get(qid)
        cols = set(p.output_columns)
        assert set(spec.keys) | set(spec.values) <= cols, qid
        assert cols <= set(spec.keys) | set(spec.values) | set(spec.optional) | {spec.rank_column}, qid


def test_repo_harness_loads_with_empty_layers():
    h = load_harness()
    assert set(h.configs) == {"C0", "C1", "C2", "C3", "C4"}
    assert set(h.stages) == {"a", "b"}
    assert h.location == "global" and h.trials == 3
    with pytest.raises(ValueError, match="公開層"):
        build_request(h, "C0", "K1", "a", "test-proj")


# --- リクエスト -------------------------------------------------------------------


def test_build_request_inline_context(tmp_path):
    h = load_harness(write_harness(tmp_path))
    req = build_request(h, "C1", "T1", "a", "test-proj")
    assert req.parent == "projects/test-proj/locations/global"
    bq = req.inline_context.datasource_references.bq
    assert [(t.project_id, t.dataset_id, t.table_id) for t in bq.table_references] == [
        ("test-proj", "c1_star", "fct_order_lines"),
        ("test-proj", "c1_star", "dim_product"),
    ]
    assert [(g.dataset_id, g.property_graph_id) for g in bq.property_graph_references] == [("c1_star", "sales_graph")]
    assert "GoogleSQL" in req.inline_context.system_instruction
    assert req.inline_context.options.datasource.big_query_max_billed_bytes == 10737418240
    assert req.model.name == "LATEST_GA_MODEL"
    text = req.messages[0].user_message.text
    assert text.startswith("2021年1月の売上を") and text.endswith("結果の列: category, sales_amount")
    # 段階 a ではスキーマの説明を足さない
    assert not bq.table_references[0].schema.description


def test_stage_b_with_dbt_manifest_adds_descriptions(tmp_path):
    manifest = {
        "nodes": {
            "model.p.fct_order_lines": {
                "resource_type": "model",
                "schema": "c1_star",
                "name": "fct_order_lines",
                "alias": "fct_order_lines",
                "description": "注文明細のファクト",
                "columns": {"line_amount": {"name": "line_amount", "description": "明細金額（税・送料なし）"}, "x": {"name": "x"}},
            },
            "test.p.t": {"resource_type": "test", "schema": "c1_star", "name": "t"},
        }
    }
    (tmp_path / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False), encoding="utf-8")
    stages = {"a": {"descriptions": "none"}, "b": {"descriptions": "dbt_manifest", "dbt_manifest": "manifest.json", "knowledge_catalog": True}}
    h = load_harness(write_harness(tmp_path, stages=stages))

    wh, client = warehouse(), FakeChatClient({"2021年1月": gemini_messages(GOOD_SQL)})
    run_loop(h, client, Scorer(wh, run_id="r"), out_dir=tmp_path / "out", configs=["C1"], stages=["b"], trials=1, log=lambda *_: None)
    tables = client.requests[0].inline_context.datasource_references.bq.table_references
    assert tables[0].schema.description == "注文明細のファクト"
    assert [(f.name, f.description) for f in tables[0].schema.fields] == [("line_amount", "明細金額（税・送料なし）")]
    assert not tables[1].schema.description  # manifest にない表はそのまま


def test_invalid_stage_description_source(tmp_path):
    with pytest.raises(ValueError, match="descriptions"):
        load_harness(write_harness(tmp_path, stages={"a": {"descriptions": "everything"}}))


# --- 応答の読み取り ---------------------------------------------------------------


def test_extract_generated_sql_takes_last():
    assert extract_generated_sql(gemini_messages("SELECT 1", "SELECT 2")) == "SELECT 2"
    assert extract_generated_sql([{"systemMessage": {"data": {"generatedSql": "SELECT 3"}}}]) == "SELECT 3"
    assert extract_generated_sql([{"system_message": {"text": {"parts": ["no sql"]}}}]) is None
    assert final_text(gemini_messages("SELECT 1")) == "カテゴリ別の売上です"


# --- ループ -----------------------------------------------------------------------


def test_run_loop_scores_saves_and_skips_done(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = warehouse(done_keys=["C1/T1/gemini/a/1"])
    client = FakeChatClient({"2021年1月": gemini_messages(BAD_SQL, GOOD_SQL)})
    out = tmp_path / "out"
    summary = run_loop(h, client, Scorer(wh, run_id="run1"), out_dir=out, configs=["C1"], log=lambda *_: None)

    # 1構成 × 1問 × 2段階 × 2試行 = 4。うち1つは実施済み
    assert summary.skipped == ["C1/T1/gemini/a/1"]
    keys = [r["attempt_key"] for r in summary.scored]
    assert keys == ["C1/T1/gemini/a/2", "C1/T1/gemini/b/1", "C1/T1/gemini/b/2"]
    assert len(client.requests) == 3
    rows = wh.inserted[ATTEMPTS_TABLE]
    assert len(rows) == 3
    assert all(r["answerer"] == "gemini" and r["correct"] and r["sql_text"] == GOOD_SQL for r in rows)

    raw_path = out / "run1" / "C1" / "T1" / "a_2.json"
    raw = json.loads(raw_path.read_text(encoding="utf-8"))
    assert raw["attempt_key"] == "C1/T1/gemini/a/2" and raw["error"] is None
    assert raw["request"]["parent"] == "projects/test-proj/locations/global"
    assert raw["messages"][-1]["system_message"]["text"]["text_type"] == "FINAL_RESPONSE"
    assert rows[0]["source_path"] == str(raw_path)


def test_rerun_skips_attempts_already_recorded(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = FakeWarehouse("test-proj").serve_attempts()
    wh.on("truth.truth_t1", T1_COLS, T1_ROWS).on("fct_order_lines", T1_COLS, T1_ROWS)
    client = FakeChatClient({"2021年1月": gemini_messages(GOOD_SQL)})
    args = dict(out_dir=tmp_path / "out", configs=["C1"], stages=["a"], trials=1, log=lambda *_: None)
    first = run_loop(h, client, Scorer(wh), **args)
    second = run_loop(h, client, Scorer(wh), **args)
    assert [r["attempt_key"] for r in first.scored] == ["C1/T1/gemini/a/1"]
    assert second.scored == [] and second.skipped == ["C1/T1/gemini/a/1"]
    assert len(client.requests) == 1


def test_wrong_and_missing_sql_are_recorded(tmp_path):
    h = load_harness(write_harness(tmp_path, questions=["T1", "K1"]))
    wh = warehouse()
    wh.on("truth.truth_k1", ["order_date", "category", "sales_amount"], [])
    client = FakeChatClient({"2021年1月": gemini_messages(BAD_SQL), "2020年12月": gemini_messages(answer="答えられません")})
    summary = run_loop(h, client, Scorer(wh), out_dir=tmp_path / "out", configs=["C1"], stages=["a"], trials=1, log=lambda *_: None)
    by_q = {r["question_id"]: r for r in summary.scored}
    assert by_q["T1"]["correct"] is False and "(Apparel) sales_amount" in by_q["T1"]["reason"]
    assert by_q["K1"]["correct"] is False and by_q["K1"]["reason"] == "SQL がない"


def test_api_error_is_not_scored(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = warehouse()
    client = FakeChatClient(error=RuntimeError("403 permission denied"))
    out = tmp_path / "out"
    summary = run_loop(h, client, Scorer(wh, run_id="r"), out_dir=out, configs=["C1"], stages=["a"], trials=1, log=lambda *_: None)
    assert summary.scored == [] and summary.api_errors[0][0] == "C1/T1/gemini/a/1"
    assert ATTEMPTS_TABLE not in wh.inserted
    raw = json.loads((out / "r" / "C1" / "T1" / "a_1.json").read_text(encoding="utf-8"))
    assert "403" in raw["error"]


def test_missing_attempts_table(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = FakeWarehouse("test-proj").fail("eval.attempts", "Not found: Table test-proj:eval.attempts")
    with pytest.raises(RuntimeError, match="init"):
        run_loop(h, FakeChatClient(), Scorer(wh), out_dir=tmp_path / "out", log=lambda *_: None)


# --- CLI --------------------------------------------------------------------------


def _no_cloud(*_):
    raise AssertionError("dry run で Google Cloud のクライアントを作ってはいけない")


def test_cli_dry_run_builds_requests_without_cloud(tmp_path, capsys):
    harness = write_harness(tmp_path)
    out = tmp_path / "out"
    code = cli.main(
        ["gemini-run", "--project", "test-proj", "--harness", str(harness), "--out-dir", str(out), "--dry-run"],
        warehouse_factory=_no_cloud,
        chat_client_factory=_no_cloud,
    )
    assert code == 0
    files = sorted(p.relative_to(out).as_posix() for p in out.rglob("*.json"))
    assert files == ["dry-run/C1/T1/a.json", "dry-run/C1/T1/b.json", "dry-run/C2/T1/a.json", "dry-run/C2/T1/b.json"]
    req = json.loads((out / "dry-run" / "C2" / "T1" / "a.json").read_text(encoding="utf-8"))
    assert req["inline_context"]["datasource_references"]["bq"]["property_graph_references"][0]["property_graph_id"] == "vault_graph"
    assert "SKIP C0/T1/a" in capsys.readouterr().err


def test_cli_gemini_run_with_fakes(tmp_path, capsys):
    harness = write_harness(tmp_path)
    wh = warehouse()
    client = FakeChatClient({"2021年1月": gemini_messages(GOOD_SQL)})
    code = cli.main(
        ["gemini-run", "--project", "test-proj", "--harness", str(harness), "--out-dir", str(tmp_path / "out"),
         "--config", "C1", "--stage", "a", "--trials", "1"],
        warehouse_factory=lambda args: wh,
        chat_client_factory=lambda args, h: client,
    )
    assert code == 0
    assert [r["attempt_key"] for r in wh.inserted[ATTEMPTS_TABLE]] == ["C1/T1/gemini/a/1"]
    assert "採点 1 件（正解 1）" in capsys.readouterr().out
