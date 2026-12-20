import json
from decimal import Decimal
from pathlib import Path

import pytest
import yaml
from google.cloud import geminidataanalytics as gda

from dbt_gcp_eval import cli
from dbt_gcp_eval.gemini import (
    DEFAULT_HARNESS_PATH,
    AgentMismatch,
    StreamStalled,
    consume_stream,
    agent_name,
    build_agent,
    build_request,
    extract_generated_sql,
    final_text,
    load_harness,
    load_prompts,
    run_stage,
    sync_agents,
    verify_agent,
)
from dbt_gcp_eval.knowledge_catalog import KcState, KcStateMismatch
from dbt_gcp_eval.scoring import ATTEMPTS_TABLE, Scorer
from dbt_gcp_eval.spec import QUESTION_IDS, load_specs
from fakes import FakeWarehouse

T1_COLS = ["category", "sales_amount"]
T1_ROWS = [("Apparel", Decimal("10.00")), ("Bags", Decimal("5.50"))]
GOOD_SQL = "SELECT category, SUM(line_amount) AS sales_amount FROM `test-proj.c1_star.fct_order_lines` GROUP BY 1"
BAD_SQL = "SELECT category, SUM(total_amount) AS sales_amount FROM `test-proj.c1_star.fct_orders` GROUP BY 1"

# 業務の定義（Knowledge Catalog の業務用語集だけに置く）。Gemini に渡す文・エージェントに入っていてはいけない
BUSINESS_RULE_WORDS = [
    "キャンセル", "返品", "返金", "America/", "タイムゾーン", "税", "送料", "現在のカテゴリ", "現在の",
    "名寄せ", "user_pseudo_id", "端末", "差し引", "注文明細", "=", "÷",
]


class FakeChatClient:
    """リクエストを記録し、問いの文の部分文字列ごとに決めた応答を返す。"""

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


class FakeAgentClient:
    """データエージェントを name → DataAgent の dict に持つ。"""

    def __init__(self, agents=None):
        self.agents = dict(agents or {})
        self.calls = []

    def get(self, name):
        self.calls.append(("get", name))
        agent = self.agents.get(name)
        return type(agent).deserialize(type(agent).serialize(agent)) if agent is not None else None

    def create(self, parent, agent_id, agent):
        name = f"{parent}/dataAgents/{agent_id}"
        assert name not in self.agents
        self.calls.append(("create", name))
        self.agents[name] = agent
        return agent

    def update(self, agent, update_paths):
        self.calls.append(("update", agent.name, tuple(update_paths)))
        self.agents[agent.name] = agent
        return agent


TERMS = [
    {"display_name": "テスト注文", "description": "実際の購入ではない注文。集計に含めない。"},
    {"display_name": "売上", "description": "キャンセルを除いた明細金額の合計。"},
]


class FakeKcChecker:
    def __init__(self, entries=0, glossary=False, terms=None):
        self.terms = list(terms if terms is not None else (TERMS if glossary else []))
        self.state = KcState(
            dbt_entry_group="projects/test-proj/locations/us/entryGroups/dbt-metadata-ingestion",
            dbt_entry_count=entries,
            glossary="projects/test-proj/locations/global/glossaries/dbt-gcp-business",
            glossary_exists=glossary,
        )
        self.calls = 0

    def observe(self):
        self.calls += 1
        return self.state

    def glossary_terms(self):
        return list(self.terms)


KC_EMPTY = dict(entries=0, glossary=False)
KC_FULL = dict(entries=12, glossary=True)


def gemini_messages(*sqls, answer="カテゴリ別の売上です"):
    msgs = [{"system_message": {"text": {"parts": ["考え中"], "text_type": "THOUGHT"}}}]
    for sql in sqls:
        msgs.append({"system_message": {"data": {"generated_sql": sql}}})
        msgs.append({"system_message": {"data": {"result": {"data": [{"category": "Apparel"}]}}}})
    msgs.append({"system_message": {"text": {"parts": [answer], "text_type": "FINAL_RESPONSE"}}})
    return msgs


def write_harness(tmp_path, **overrides) -> Path:
    data = yaml.safe_load(DEFAULT_HARNESS_PATH.read_text(encoding="utf-8"))
    data["configs"]["C0"] = {"tables": ["c1_star.fct_order_lines", "c1_star.dim_product"], "property_graphs": []}
    data["configs"]["C1"] = {
        "tables": ["c1_star.fct_order_lines", "c1_star.dim_product"],
        "property_graphs": ["c1_star.sales_graph"],
    }
    # C2〜C4 は本物の harness.yaml の名前に依存しないよう、公開層を空にしておく（空の構成は回さない）
    for k in ("C2", "C3", "C4"):
        data["configs"][k] = {"tables": [], "property_graphs": []}
    data["questions"] = ["T1"]
    data["trials"] = 2
    data.update(overrides)
    path = tmp_path / "harness.yaml"
    path.write_text(yaml.safe_dump(data, allow_unicode=True), encoding="utf-8")
    return path


def synced_agents(h, configs=("C0", "C1")):
    client = FakeAgentClient()
    sync_agents(h, client, "test-proj", configs=list(configs), log=lambda *_: None)
    return client


def warehouse(done_keys=()):
    wh = FakeWarehouse("test-proj")
    wh.on("FROM `test-proj.eval.attempts`", ["attempt_key"], [(k,) for k in done_keys])
    wh.on("truth.truth_t1", T1_COLS, T1_ROWS)
    wh.on("fct_order_lines", T1_COLS, T1_ROWS, job_id="j-good", bytes_processed=100)
    wh.on("fct_orders", T1_COLS, [("Apparel", Decimal("12.00")), ("Bags", Decimal("5.50"))], job_id="j-bad")
    return wh


def run(h, stage, chat, agents, kc, wh, tmp_path, **kw):
    kw.setdefault("log", lambda *_: None)
    return run_stage(h, stage, chat, agents, kc, Scorer(wh, run_id=kw.pop("run_id", "r")), out_dir=tmp_path / "out", **kw)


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


# フェーズ E1・E2・E6（F*・H*・P*）は fan-out・たどり方・時点だけを見るため、定義を問いの文に書く（specs/prompts_ja.yaml）
DEFINITION_FREE_IDS = [q for q in QUESTION_IDS if q[0] not in "FHPN"]


@pytest.mark.parametrize("qid", DEFINITION_FREE_IDS)
def test_text_user_has_no_business_rules(qid):
    p = load_prompts()[qid]
    assert p.text_user.strip() and p.text_user != p.text
    found = [w for w in BUSINESS_RULE_WORDS if w in p.text_user]
    assert not found, f"{qid} の text_user に業務の定義: {found}"


def test_t1_keeps_point_in_time_category():
    # 問いそのものが「購入時点のカテゴリ」を聞いているので残す
    assert "購入した時点" in load_prompts()["T1"].text_user


def test_repo_harness_loads_with_all_public_layers(tmp_path):
    h = load_harness()
    assert set(h.configs) == {"C0", "C1", "C2", "C3", "C4"}
    assert h.stages == ("kc_off", "kc_on", "kc_import")
    assert h.location == "global" and h.trials == 3 and h.agent_id_prefix == "dbt-gcp"
    kc = h.knowledge_catalog
    assert (kc.dbt_entry_group.location, kc.dbt_entry_group.id) == ("us", "dbt-metadata-ingestion")
    assert kc.glossary.id == "dbt-gcp-business"
    assert not [w for w in BUSINESS_RULE_WORDS if w in h.system_instruction]
    # 本物の harness.yaml は5構成すべての公開層が埋まっている。C0 には Graph がない
    for name in ("C0", "C1", "C2", "C3", "C4"):
        assert h.configs[name].tables, name
    assert not h.configs["C0"].property_graphs
    assert all(h.configs[n].property_graphs for n in ("C1", "C2", "C3", "C4"))
    # 公開層が空の構成からはエージェントを作れない
    empty = load_harness(write_harness(tmp_path, configs={**yaml.safe_load(DEFAULT_HARNESS_PATH.read_text(encoding="utf-8"))["configs"], "C0": {"tables": [], "property_graphs": []}}))
    with pytest.raises(ValueError, match="公開層"):
        build_agent(empty, "C0", "test-proj")


def test_unknown_stage_is_rejected(tmp_path):
    with pytest.raises(ValueError, match="段階"):
        load_harness(write_harness(tmp_path, stages=["a", "b"]))


# --- エージェント -----------------------------------------------------------------


def test_build_agent_has_only_public_layer(tmp_path):
    h = load_harness(write_harness(tmp_path))
    agent = build_agent(h, "C1", "test-proj")
    assert agent.name == "projects/test-proj/locations/global/dataAgents/dbt-gcp-c1"
    ctx = agent.data_analytics_agent.published_context
    assert gda.Context.to_dict(ctx) == gda.Context.to_dict(agent.data_analytics_agent.staging_context)
    bq = ctx.datasource_references.bq
    assert [(t.project_id, t.dataset_id, t.table_id) for t in bq.table_references] == [
        ("test-proj", "c1_star", "fct_order_lines"),
        ("test-proj", "c1_star", "dim_product"),
    ]
    assert [(g.dataset_id, g.property_graph_id) for g in bq.property_graph_references] == [("c1_star", "sales_graph")]
    assert "GoogleSQL" in ctx.system_instruction
    assert ctx.options.datasource.big_query_max_billed_bytes == 10737418240
    # 業務の定義や公開層の外へ広げるものは入れない
    assert list(ctx.glossary_terms) == [] and list(ctx.example_queries) == []
    assert not bq.search_scope.include_project_ids and not bq.search_scope.include_dataset_references
    assert not bq.table_references[0].schema.description

    c0 = build_agent(h, "C0", "test-proj").data_analytics_agent.published_context
    assert list(c0.datasource_references.bq.property_graph_references) == []  # C0 に Graph は入れない


def test_sync_agents_is_idempotent(tmp_path):
    h = load_harness(write_harness(tmp_path))
    client = FakeAgentClient()
    first = sync_agents(h, client, "test-proj", log=lambda *_: None)
    assert first == {"C0": "created", "C1": "created", "C2": "skipped", "C3": "skipped", "C4": "skipped"}
    second = sync_agents(h, client, "test-proj", log=lambda *_: None)
    assert second["C0"] == second["C1"] == "unchanged"
    assert [c for c in client.calls if c[0] != "get"] == [
        ("create", agent_name(h, "C0", "test-proj")),
        ("create", agent_name(h, "C1", "test-proj")),
    ]

    # 公開層を変えたら published と staging を上書きする
    h2 = load_harness(write_harness(tmp_path, configs={"C1": {"tables": ["c1_star.fct_order_lines"], "property_graphs": []}}))
    assert sync_agents(h2, client, "test-proj", configs=["C1"], log=lambda *_: None) == {"C1": "updated"}
    upd = [c for c in client.calls if c[0] == "update"][0]
    assert "data_analytics_agent.published_context" in upd[2] and "data_analytics_agent.staging_context" in upd[2]


def test_sync_explicit_empty_config_is_error(tmp_path):
    h = load_harness(write_harness(tmp_path))
    with pytest.raises(ValueError, match="C2 の公開層"):
        sync_agents(h, FakeAgentClient(), "test-proj", configs=["C2"], log=lambda *_: None)


def test_verify_agent_catches_wrong_contents(tmp_path):
    h = load_harness(write_harness(tmp_path))
    client = synced_agents(h)
    assert verify_agent(h, client, "C0", "test-proj").endswith("/dataAgents/dbt-gcp-c0")

    # C0 のエージェントに Graph が入っている（取り違え）
    name = agent_name(h, "C0", "test-proj")
    client.agents[name].data_analytics_agent.published_context.datasource_references.bq.property_graph_references = [
        gda.BigQueryPropertyGraphReference(project_id="test-proj", dataset_id="c1_star", property_graph_id="sales_graph")
    ]
    with pytest.raises(AgentMismatch, match="property_graphs"):
        verify_agent(h, client, "C0", "test-proj")

    # 用語集がエージェントに足されている
    client = synced_agents(h)
    client.agents[agent_name(h, "C1", "test-proj")].data_analytics_agent.published_context.glossary_terms = [
        gda.GlossaryTerm(display_name="売上", description="キャンセルを除いた明細金額の合計")
    ]
    with pytest.raises(AgentMismatch, match="glossary_terms"):
        verify_agent(h, client, "C1", "test-proj")

    with pytest.raises(AgentMismatch, match="agents-sync"):
        verify_agent(h, FakeAgentClient(), "C1", "test-proj")


# --- リクエスト -------------------------------------------------------------------


def test_build_request_uses_data_agent_and_text_user(tmp_path):
    h = load_harness(write_harness(tmp_path))
    req = build_request(h, "C1", "T1", "test-proj")
    assert req.parent == "projects/test-proj/locations/global"
    assert req.data_agent_context.data_agent == "projects/test-proj/locations/global/dataAgents/dbt-gcp-c1"
    assert req.data_agent_context.context_version == gda.DataAgentContext.ContextVersion.PUBLISHED
    assert "inline_context" not in req  # stateless の inline context は使わない
    assert req.model.name == "LATEST_GA_MODEL"
    text = req.messages[0].user_message.text
    assert text == "2021年1月の売上を、購入した時点の商品カテゴリ別に出してください。\n\n結果の列: category, sales_amount"


@pytest.mark.parametrize("qid", DEFINITION_FREE_IDS)
def test_rendered_prompt_has_no_business_rules(tmp_path, qid):
    h = load_harness(write_harness(tmp_path))
    text = build_request(h, "C1", qid, "test-proj").messages[0].user_message.text
    assert not [w for w in BUSINESS_RULE_WORDS if w in text], qid
    assert h.prompts[qid].text.strip() not in text


# --- 応答の読み取り ---------------------------------------------------------------


def test_extract_generated_sql_takes_last():
    assert extract_generated_sql(gemini_messages("SELECT 1", "SELECT 2")) == "SELECT 2"
    assert extract_generated_sql([{"systemMessage": {"data": {"generatedSql": "SELECT 3"}}}]) == "SELECT 3"
    assert extract_generated_sql([{"system_message": {"text": {"parts": ["no sql"]}}}]) is None
    assert final_text(gemini_messages("SELECT 1")) == "カテゴリ別の売上です"


# --- 段階と Knowledge Catalog -----------------------------------------------------


@pytest.mark.parametrize(
    "stage, kc, message",
    [
        ("kc_off", dict(entries=3, glossary=False), "エントリが 3 件ある"),
        ("kc_off", dict(entries=0, glossary=True), "業務用語集 .* がある"),
        ("kc_on", dict(entries=0, glossary=True), "エントリがない"),
        ("kc_on", dict(entries=5, glossary=False), "業務用語集 .* がない"),
    ],
)
def test_stage_aborts_when_kc_state_does_not_match(tmp_path, stage, kc, message):
    h = load_harness(write_harness(tmp_path))
    chat, wh = FakeChatClient(), warehouse()
    with pytest.raises(KcStateMismatch, match=message):
        run(h, stage, chat, synced_agents(h), FakeKcChecker(**kc), wh, tmp_path)
    assert chat.requests == [] and ATTEMPTS_TABLE not in wh.inserted


def test_stage_aborts_when_agent_is_wrong_before_any_chat(tmp_path):
    h = load_harness(write_harness(tmp_path))
    chat = FakeChatClient()
    with pytest.raises(AgentMismatch):
        run(h, "kc_off", chat, synced_agents(h, configs=["C1"]), FakeKcChecker(**KC_EMPTY), warehouse(), tmp_path)
    assert chat.requests == []


def test_kc_off_then_kc_on(tmp_path):
    h = load_harness(write_harness(tmp_path))
    agents = synced_agents(h)
    wh = FakeWarehouse("test-proj").serve_attempts()
    wh.on("truth.truth_t1", T1_COLS, T1_ROWS).on("fct_order_lines", T1_COLS, T1_ROWS)
    chat = FakeChatClient({"2021年1月": gemini_messages(GOOD_SQL)})
    off = run(h, "kc_off", chat, agents, FakeKcChecker(**KC_EMPTY), wh, tmp_path, configs=["C1"], trials=1)
    on = run(h, "kc_on", chat, agents, FakeKcChecker(**KC_FULL), wh, tmp_path, configs=["C1"], trials=1)
    assert [r["attempt_key"] for r in off.scored] == ["C1/T1/gemini/kc_off/1"]
    assert [r["attempt_key"] for r in on.scored] == ["C1/T1/gemini/kc_on/1"]
    # 段階でリクエストは変わらない（違いは Knowledge Catalog の状態だけ）
    assert type(chat.requests[0]).to_dict(chat.requests[0]) == type(chat.requests[1]).to_dict(chat.requests[1])
    assert on.knowledge_catalog.dbt_entry_count == 12


# --- ループ -----------------------------------------------------------------------


def test_run_stage_scores_saves_and_skips_done(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = warehouse(done_keys=["C1/T1/gemini/kc_off/1"])
    chat = FakeChatClient({"2021年1月": gemini_messages(BAD_SQL, GOOD_SQL)})
    summary = run(h, "kc_off", chat, synced_agents(h), FakeKcChecker(**KC_EMPTY), wh, tmp_path, run_id="run1")

    # 公開層のある C0・C1 × 1問 × 2試行 = 4。うち1つは実施済み
    assert summary.skipped == ["C1/T1/gemini/kc_off/1"]
    keys = [r["attempt_key"] for r in summary.scored]
    assert keys == ["C0/T1/gemini/kc_off/1", "C0/T1/gemini/kc_off/2", "C1/T1/gemini/kc_off/2"]
    assert len(chat.requests) == 3
    rows = wh.inserted[ATTEMPTS_TABLE]
    assert all(r["answerer"] == "gemini" and r["correct"] and r["context_stage"] == "kc_off" for r in rows)

    raw_path = tmp_path / "out" / "run1" / "C1" / "T1" / "kc_off_2.json"
    raw = json.loads(raw_path.read_text(encoding="utf-8"))
    assert raw["attempt_key"] == "C1/T1/gemini/kc_off/2" and raw["error"] is None
    assert raw["stage"] == "kc_off"
    assert raw["knowledge_catalog"]["dbt_entry_count"] == 0 and raw["knowledge_catalog"]["glossary_exists"] is False
    assert raw["data_agent"].endswith("/dataAgents/dbt-gcp-c1")
    assert raw["request"]["data_agent_context"]["context_version"] == "PUBLISHED"
    assert raw["messages"][-1]["system_message"]["text"]["text_type"] == "FINAL_RESPONSE"
    assert rows[-1]["source_path"] == str(raw_path)


def test_redo_reruns_done_trials(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = warehouse(done_keys=["C1/T1/gemini/kc_off/1", "C1/T1/gemini/kc_off/2"])
    chat = FakeChatClient({"2021年1月": gemini_messages(GOOD_SQL)})
    summary = run(h, "kc_off", chat, synced_agents(h), FakeKcChecker(**KC_EMPTY), wh, tmp_path, configs=["C1"], redo=True)
    assert summary.skipped == []
    assert [r["attempt_key"] for r in summary.scored] == ["C1/T1/gemini/kc_off/1", "C1/T1/gemini/kc_off/2"]


def test_consume_stream_returns_all_messages():
    assert consume_stream(lambda: iter([1, 2, 3]), lambda m: m * 10, deadline_s=5) == [10, 20, 30]


def test_consume_stream_reraises_stream_error():
    def broken():
        yield 1
        raise RuntimeError("503 stream removed")

    with pytest.raises(RuntimeError, match="503"):
        consume_stream(broken, lambda m: m, deadline_s=5)


def test_consume_stream_gives_up_on_a_stalled_stream():
    import threading

    release = threading.Event()
    cancelled = []

    class Stalled:
        def __iter__(self):
            yield "first"
            release.wait(10)  # 接続が切れたあと何も届かないストリーム

        def cancel(self):
            cancelled.append(True)
            release.set()

    with pytest.raises(StreamStalled, match="1 件まで"):
        consume_stream(Stalled, lambda m: m, deadline_s=0.2)
    assert cancelled == [True]


def test_wrong_and_missing_sql_are_recorded(tmp_path):
    h = load_harness(write_harness(tmp_path, questions=["T1", "K1"]))
    wh = warehouse()
    wh.on("truth.truth_k1", ["order_date", "category", "sales_amount"], [])
    chat = FakeChatClient({"2021年1月": gemini_messages(BAD_SQL), "2020年12月": gemini_messages(answer="答えられません")})
    summary = run(h, "kc_on", chat, synced_agents(h), FakeKcChecker(**KC_FULL), wh, tmp_path, configs=["C1"], trials=1)
    by_q = {r["question_id"]: r for r in summary.scored}
    assert by_q["T1"]["correct"] is False and "(Apparel) sales_amount" in by_q["T1"]["reason"]
    assert by_q["K1"]["correct"] is False and by_q["K1"]["reason"] == "SQL がない"


def test_api_error_is_not_scored(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = warehouse()
    chat = FakeChatClient(error=RuntimeError("403 permission denied"))
    summary = run(h, "kc_off", chat, synced_agents(h), FakeKcChecker(**KC_EMPTY), wh, tmp_path, configs=["C1"], trials=1)
    assert summary.scored == [] and summary.api_errors[0][0] == "C1/T1/gemini/kc_off/1"
    assert ATTEMPTS_TABLE not in wh.inserted
    raw = json.loads((tmp_path / "out" / "r" / "C1" / "T1" / "kc_off_1.json").read_text(encoding="utf-8"))
    assert "403" in raw["error"]


def test_missing_attempts_table(tmp_path):
    h = load_harness(write_harness(tmp_path))
    wh = FakeWarehouse("test-proj").fail("eval.attempts", "Not found: Table test-proj:eval.attempts")
    with pytest.raises(RuntimeError, match="init"):
        run(h, "kc_off", FakeChatClient(), synced_agents(h), FakeKcChecker(**KC_EMPTY), wh, tmp_path)


# --- CLI --------------------------------------------------------------------------


def _no_cloud(*_):
    raise AssertionError("dry run で Google Cloud のクライアントを作ってはいけない")


def test_cli_dry_run_builds_agents_and_requests_without_cloud(tmp_path, capsys):
    harness = write_harness(tmp_path)
    out = tmp_path / "out"
    code = cli.main(
        ["gemini-run", "--project", "test-proj", "--harness", str(harness), "--out-dir", str(out), "--dry-run"],
        warehouse_factory=_no_cloud, chat_client_factory=_no_cloud, agent_client_factory=_no_cloud, kc_factory=_no_cloud,
    )
    assert code == 0
    files = sorted(p.relative_to(out).as_posix() for p in out.rglob("*.json"))
    assert files == ["dry-run/C0/T1.json", "dry-run/C1/T1.json", "dry-run/agents/C0.json", "dry-run/agents/C1.json"]
    agent = json.loads((out / "dry-run" / "agents" / "C1.json").read_text(encoding="utf-8"))
    bq = agent["data_analytics_agent"]["published_context"]["datasource_references"]["bq"]
    assert bq["property_graph_references"][0]["property_graph_id"] == "sales_graph"
    req = json.loads((out / "dry-run" / "C0" / "T1.json").read_text(encoding="utf-8"))
    assert req["data_agent_context"]["data_agent"].endswith("/dataAgents/dbt-gcp-c0")
    assert "SKIP C2" in capsys.readouterr().err


def test_cli_agents_sync(tmp_path, capsys):
    client = FakeAgentClient()
    code = cli.main(
        ["agents-sync", "--project", "test-proj", "--harness", str(write_harness(tmp_path))],
        warehouse_factory=_no_cloud, agent_client_factory=lambda args, h: client,
    )
    assert code == 0 and len(client.agents) == 2
    assert "C0: created" in capsys.readouterr().out


def test_cli_gemini_run_requires_stage(tmp_path, capsys):
    code = cli.main(
        ["gemini-run", "--project", "test-proj", "--harness", str(write_harness(tmp_path))],
        warehouse_factory=_no_cloud, chat_client_factory=_no_cloud, agent_client_factory=_no_cloud, kc_factory=_no_cloud,
    )
    assert code == 2 and "--stage" in capsys.readouterr().err


def test_cli_gemini_run_with_fakes(tmp_path, capsys):
    harness = write_harness(tmp_path)
    h = load_harness(harness)
    wh = warehouse()
    chat = FakeChatClient({"2021年1月": gemini_messages(GOOD_SQL)})
    argv = ["gemini-run", "--project", "test-proj", "--harness", str(harness), "--out-dir", str(tmp_path / "out"),
            "--config", "C1", "--stage", "kc_off", "--trials", "1"]
    factories = dict(
        warehouse_factory=lambda args: wh,
        chat_client_factory=lambda args, _: chat,
        agent_client_factory=lambda args, _: synced_agents(h),
    )
    assert cli.main(argv, kc_factory=lambda args, _: FakeKcChecker(**KC_EMPTY), **factories) == 0
    assert [r["attempt_key"] for r in wh.inserted[ATTEMPTS_TABLE]] == ["C1/T1/gemini/kc_off/1"]
    out = capsys.readouterr().out
    assert "段階 kc_off: 採点 1 件" in out and "正解 1 / 1" in out

    # KC の状態が合わなければ止める（終了コード 2・日本語のメッセージ）
    assert cli.main(argv, kc_factory=lambda args, _: FakeKcChecker(**KC_FULL), **factories) == 2
    assert "段階 kc_off を流せない" in capsys.readouterr().err


# --- kc_import（用語集をエージェントに写す） ----------------------------------------------


def test_kc_import_uses_separate_agent_with_glossary_terms(tmp_path):
    h = load_harness(write_harness(tmp_path))
    agent = build_agent(h, "C1", "test-proj", "kc_import", TERMS)
    assert agent.name.endswith("/dataAgents/dbt-gcp-c1-kci")
    ctx = agent.data_analytics_agent.published_context
    assert [(t.display_name, t.description) for t in ctx.glossary_terms] == [(t["display_name"], t["description"]) for t in TERMS]
    # 用語集のほかは kc_off / kc_on のエージェントと同じ
    base = build_agent(h, "C1", "test-proj").data_analytics_agent.published_context
    assert list(base.glossary_terms) == []
    assert base.datasource_references == ctx.datasource_references and base.system_instruction == ctx.system_instruction
    # kc_off / kc_on では用語を渡しても写さない
    assert list(build_agent(h, "C1", "test-proj", "kc_on", TERMS).data_analytics_agent.published_context.glossary_terms) == []
    with pytest.raises(ValueError, match="用語"):
        build_agent(h, "C1", "test-proj", "kc_import", [])


def test_kc_import_sync_and_run(tmp_path):
    h = load_harness(write_harness(tmp_path))
    agents = synced_agents(h)
    assert sync_agents(h, agents, "test-proj", configs=["C1"], stage="kc_import", glossary_terms=TERMS, log=lambda *_: None) == {
        "C1": "created"
    }
    # 既存のエージェント（kc_off / kc_on 用）は触らない
    assert verify_agent(h, agents, "C1", "test-proj").endswith("/dataAgents/dbt-gcp-c1")
    wh = FakeWarehouse("test-proj").serve_attempts()
    wh.on("truth.truth_t1", T1_COLS, T1_ROWS).on("fct_order_lines", T1_COLS, T1_ROWS)
    chat = FakeChatClient({"2021年1月": gemini_messages(GOOD_SQL)})
    summary = run(h, "kc_import", chat, agents, FakeKcChecker(**KC_FULL), wh, tmp_path, configs=["C1"], trials=1, run_id="ri")
    assert [r["attempt_key"] for r in summary.scored] == ["C1/T1/gemini/kc_import/1"]
    assert chat.requests[0].data_agent_context.data_agent.endswith("/dataAgents/dbt-gcp-c1-kci")
    raw = json.loads((tmp_path / "out" / "ri" / "C1" / "T1" / "kc_import_1.json").read_text(encoding="utf-8"))
    assert raw["data_agent"].endswith("/dataAgents/dbt-gcp-c1-kci")

    # Knowledge Catalog の用語が変わったら、エージェントを揃え直すまで流さない
    changed = FakeKcChecker(**KC_FULL, terms=TERMS + [{"display_name": "CVR", "description": "閲覧者のうち購入者の割合。"}])
    with pytest.raises(AgentMismatch, match="agents-sync --stage kc_import"):
        run(h, "kc_import", chat, agents, changed, wh, tmp_path, configs=["C1"], trials=1)
    # 用語集が空なら止める
    with pytest.raises(ValueError, match="用語がない"):
        run(h, "kc_import", chat, agents, FakeKcChecker(**KC_FULL, terms=[]), wh, tmp_path, configs=["C1"], trials=1)
    # KC がない状態では kc_import も流さない
    with pytest.raises(KcStateMismatch):
        run(h, "kc_import", chat, agents, FakeKcChecker(**KC_EMPTY), wh, tmp_path, configs=["C1"], trials=1)


def test_cli_agents_sync_kc_import(tmp_path, capsys):
    client = FakeAgentClient()
    code = cli.main(
        ["agents-sync", "--project", "test-proj", "--harness", str(write_harness(tmp_path)), "--stage", "kc_import"],
        warehouse_factory=_no_cloud, agent_client_factory=lambda args, h: client,
        kc_factory=lambda args, h: FakeKcChecker(**KC_FULL),
    )
    assert code == 0
    assert sorted(n.rsplit("/", 1)[1] for n in client.agents) == ["dbt-gcp-c0-kci", "dbt-gcp-c1-kci"]
    out = capsys.readouterr().out
    assert "用語を 2 件読みました" in out and "C1: created" in out
