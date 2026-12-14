"""Conversational Analytics API（geminidataanalytics v1）のデータエージェントで Gemini に解かせる。

- 構成ごとにデータエージェントを1つ作る（`agents-sync`）。中身は公開層（Mart と Graph。C2 は Graph と履歴 view）と
  system instruction だけ。業務用語集・業務の定義・例のクエリは入れない
- 段階は KC なし（kc_off）/ KC あり（kc_on）/ KC あり + 用語集の取り込み（kc_import）。
  リクエストでは切り替えられないので、流す順番で分ける:
  Knowledge Catalog が空のうちに kc_off を全部流し、業務用語集と dbt の取り込みを作ってから kc_on を流す
- kc_on では、列に紐づけた用語を API のデータエージェントが読んだ形跡がなかった（cafenoctua/notes#137）。
  kc_import は、BigQuery の画面の「Knowledge Catalog の用語集を取り込む」と同じことを API で行う:
  agents-sync --stage kc_import が用語集の用語（名前と説明）を読み、別のエージェント（ID の末尾 -kci）の
  glossary_terms に写す。定義の置き場は Knowledge Catalog だけのまま（写すのはエージェントを作るときだけ）
  段階を流す前に Knowledge Catalog の状態を確かめ、合わなければ止める（knowledge_catalog.py）
- 問いは specs/prompts_ja.yaml の text_user（業務の定義を含まない文）と結果の列だけを渡す
- 応答の DataMessage.generated_sql を U1 の採点に渡す
"""

from __future__ import annotations

import datetime as dt
import json
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable, Protocol

import yaml

from .knowledge_catalog import KcChecker, KcSettings, KcState, require_stage_state
from .scoring import Attempt, Scorer, attempt_key
from .spec import CONFIG_IDS, QUESTION_IDS
from .warehouse import QueryError

EVAL_DIR = Path(__file__).resolve().parents[2]
DEFAULT_HARNESS_PATH = EVAL_DIR / "harness.yaml"
DEFAULT_PROMPTS_PATH = EVAL_DIR / "specs" / "prompts_ja.yaml"
DEFAULT_OUT_DIR = EVAL_DIR / "out"

# 段階 → Knowledge Catalog に dbt の意味（業務用語集 + dbt のメタデータ）が入っているべきか
STAGES = {"kc_off": False, "kc_on": True, "kc_import": True}
# 段階 → Knowledge Catalog の用語集をエージェントの glossary_terms に取り込むか（別のエージェントを使う）
GLOSSARY_IMPORT_STAGES = {"kc_import": "kci"}


# --- 設定 -----------------------------------------------------------------------


@dataclass(frozen=True)
class Prompt:
    question_id: str
    text: str  # 人向け（業務の定義まで書いた文）。Gemini には渡さない
    text_user: str  # Gemini に渡す文（期間・粒度・ほしい結果だけ）
    output_columns: tuple[str, ...]

    def render(self, template: str) -> str:
        return template.format(text_user=self.text_user.strip(), columns=", ".join(self.output_columns))


@dataclass(frozen=True)
class ConfigContext:
    """構成ごとに渡す公開層。テーブルは `dataset.table`、Graph は `dataset.graph`。"""

    config: str
    tables: tuple[str, ...] = ()
    property_graphs: tuple[str, ...] = ()

    @property
    def has_layer(self) -> bool:
        return bool(self.tables or self.property_graphs)


@dataclass(frozen=True)
class HarnessConfig:
    location: str
    agent_id_prefix: str
    system_instruction: str
    prompt_template: str
    trials: int
    configs: dict[str, ConfigContext]
    stages: tuple[str, ...]
    questions: tuple[str, ...]
    prompts: dict[str, Prompt]
    knowledge_catalog: KcSettings = field(default_factory=KcSettings)
    max_billed_bytes: int | None = None
    timeout_s: float = 300.0
    model: str | None = None
    thinking_mode: str | None = None


def load_prompts(path: Path | str = DEFAULT_PROMPTS_PATH) -> dict[str, Prompt]:
    data = yaml.safe_load(Path(path).read_text(encoding="utf-8"))
    prompts = {}
    for qid, q in (data.get("questions") or {}).items():
        prompts[qid.upper()] = Prompt(qid.upper(), q["text"], q["text_user"], tuple(q["output_columns"]))
    return prompts


def load_harness(path: Path | str = DEFAULT_HARNESS_PATH, prompts_path: Path | str = DEFAULT_PROMPTS_PATH) -> HarnessConfig:
    path = Path(path)
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    configs = {}
    for cid, c in (data.get("configs") or {}).items():
        cid = cid.upper()
        if cid not in CONFIG_IDS:
            raise ValueError(f"harness: 知らない構成 {cid}")
        c = c or {}
        configs[cid] = ConfigContext(cid, tuple(c.get("tables") or ()), tuple(c.get("property_graphs") or ()))
    stages = tuple(str(s).lower() for s in (data.get("stages") or STAGES))
    unknown_stages = [s for s in stages if s not in STAGES]
    if unknown_stages:
        raise ValueError(f"harness: 段階は {', '.join(STAGES)} のどれか: {unknown_stages}")
    questions = tuple(q.upper() for q in (data.get("questions") or QUESTION_IDS))
    unknown = [q for q in questions if q not in QUESTION_IDS]
    if unknown:
        raise ValueError(f"harness: 知らない問い {unknown}")
    return HarnessConfig(
        location=data.get("location", "global"),
        agent_id_prefix=data.get("agent_id_prefix", "dbt-gcp"),
        system_instruction=data["system_instruction"],
        prompt_template=data.get("prompt_template", "{text_user}\n\n結果の列: {columns}"),
        trials=int(data.get("trials", 3)),
        configs=configs,
        stages=stages,
        questions=questions,
        prompts=load_prompts(prompts_path),
        knowledge_catalog=KcSettings.from_dict(data.get("knowledge_catalog") or {}),
        max_billed_bytes=data.get("max_billed_bytes"),
        timeout_s=float(data.get("timeout_s", 300)),
        model=data.get("model"),
        thinking_mode=data.get("thinking_mode"),
    )


# --- データエージェント -----------------------------------------------------------


def _split_ref(ref: str, project: str) -> tuple[str, str, str]:
    parts = ref.split(".")
    if len(parts) == 2:
        return project, parts[0], parts[1]
    if len(parts) == 3:
        return parts[0], parts[1], parts[2]
    raise ValueError(f"`dataset.name` か `project.dataset.name` で書く: {ref}")


def agent_id(harness: HarnessConfig, config: str, stage: str | None = None) -> str:
    """データエージェントの ID（決まった値。例: dbt-gcp-c0。用語集を取り込む段階は dbt-gcp-c0-kci）。"""
    suffix = GLOSSARY_IMPORT_STAGES.get((stage or "").lower())
    return f"{harness.agent_id_prefix}-{config.lower()}" + (f"-{suffix}" if suffix else "")


def parent_of(harness: HarnessConfig, project: str) -> str:
    return f"projects/{project}/locations/{harness.location}"


def agent_name(harness: HarnessConfig, config: str, project: str, stage: str | None = None) -> str:
    return f"{parent_of(harness, project)}/dataAgents/{agent_id(harness, config, stage)}"


def imports_glossary(stage: str | None) -> bool:
    return (stage or "").lower() in GLOSSARY_IMPORT_STAGES


def build_agent_context(harness: HarnessConfig, config: str, project: str, glossary_terms=None):
    """エージェントの context。公開層と system instruction だけ（例のクエリ・検索範囲は入れない）。

    glossary_terms（Knowledge Catalog の用語集から読んだ用語）を渡したときだけ、用語を写す（kc_import）。
    """
    from google.cloud import geminidataanalytics as gda

    ctx_cfg = harness.configs.get(config)
    if ctx_cfg is None:
        raise ValueError(f"harness.yaml に構成 {config} がない")
    if not ctx_cfg.has_layer:
        raise ValueError(f"{config} の公開層（tables / property_graphs）が未設定")

    table_refs = []
    for ref in ctx_cfg.tables:
        p, d, t = _split_ref(ref, project)
        table_refs.append(gda.BigQueryTableReference(project_id=p, dataset_id=d, table_id=t))
    graph_refs = []
    for ref in ctx_cfg.property_graphs:
        p, d, g = _split_ref(ref, project)
        graph_refs.append(gda.BigQueryPropertyGraphReference(project_id=p, dataset_id=d, property_graph_id=g))

    ctx = gda.Context()
    ctx.system_instruction = harness.system_instruction
    ctx.datasource_references.bq.table_references = table_refs
    ctx.datasource_references.bq.property_graph_references = graph_refs
    if harness.max_billed_bytes:
        ctx.options.datasource.big_query_max_billed_bytes = int(harness.max_billed_bytes)
    if glossary_terms:
        ctx.glossary_terms = [
            gda.GlossaryTerm(display_name=t["display_name"], description=t["description"]) for t in glossary_terms
        ]
    return ctx


def build_agent(harness: HarnessConfig, config: str, project: str, stage: str | None = None, glossary_terms=None):
    """構成のデータエージェント。staging と published に同じ context を入れる（chat は published を使う）。"""
    from google.cloud import geminidataanalytics as gda

    importing = imports_glossary(stage)
    if importing and not glossary_terms:
        raise ValueError(f"段階 {stage} は Knowledge Catalog の用語集の用語を写すが、用語が読めていない（用語集がない？）")
    ctx = build_agent_context(harness, config, project, glossary_terms if importing else None)
    agent = gda.DataAgent(
        name=agent_name(harness, config, project, stage),
        display_name=f"dbt-gcp-enhance {config}" + ("（用語集を取り込み）" if importing else ""),
        description=f"dbt-gcp-enhance の検証用（構成 {config} の公開層だけ"
        + ("。Knowledge Catalog の業務用語集を取り込む）" if importing else "）"),
        labels={"app": "dbt-gcp-eval", "config": config.lower()} | ({"stage": stage.lower()} if importing else {}),
    )
    agent.data_analytics_agent.staging_context = ctx
    agent.data_analytics_agent.published_context = ctx
    return agent


AGENT_UPDATE_PATHS = (
    "display_name",
    "description",
    "labels",
    "data_analytics_agent.staging_context",
    "data_analytics_agent.published_context",
)


def context_summary(ctx) -> dict[str, Any]:
    """エージェントの context のうち、こちらで決める部分と、入っていてはいけない部分を取り出す。

    サーバーが足す項目（導出された関係など）で差が出ないよう、全体ではなくここだけを比べる。
    """
    from google.cloud import geminidataanalytics as gda

    d = gda.Context.to_dict(ctx, use_integers_for_enums=False) if ctx is not None else {}
    refs = d.get("datasource_references") or {}
    bq = refs.get("bq") or {}
    scope = bq.get("search_scope") or {}
    max_bytes = ((d.get("options") or {}).get("datasource") or {}).get("big_query_max_billed_bytes")
    return {
        "system_instruction": d.get("system_instruction") or "",
        "tables": sorted(f"{t['project_id']}.{t['dataset_id']}.{t['table_id']}" for t in bq.get("table_references") or []),
        "property_graphs": sorted(
            f"{g['project_id']}.{g['dataset_id']}.{g['property_graph_id']}" for g in bq.get("property_graph_references") or []
        ),
        "max_billed_bytes": int(max_bytes) if max_bytes else None,
        # 用語集（kc_import だけ。Knowledge Catalog から写したものと一致すること）
        "glossary_terms": sorted([t.get("display_name", ""), t.get("description", "")] for t in d.get("glossary_terms") or []),
        # 入っていてはいけないもの（業務の定義を足すもの、公開層の外へ広げるもの）
        "example_queries": len(d.get("example_queries") or []),
        "search_scope": bool(scope.get("include_project_ids") or scope.get("include_dataset_references")),
        "other_datasources": bool(refs.get("looker") or refs.get("studio")),
    }


def _contexts(agent) -> tuple[Any, Any]:
    if agent is None:
        return None, None
    return agent.data_analytics_agent.published_context, agent.data_analytics_agent.staging_context


class AgentClient(Protocol):
    def get(self, name: str):
        """DataAgent を返す。なければ None。"""
        ...

    def create(self, parent: str, agent_id: str, agent):
        ...

    def update(self, agent, update_paths: Iterable[str]):
        ...


class GeminiAgentClient:
    """DataAgentServiceClient（v1）で動く本物。認証は ADC か、渡した credentials（impersonation）。"""

    def __init__(self, location: str = "global", credentials=None) -> None:
        from google.cloud import geminidataanalytics as gda

        self._client = gda.DataAgentServiceClient(client_options=_client_options(location), credentials=credentials)

    def get(self, name: str):
        from google.api_core import exceptions as gexc

        try:
            return self._client.get_data_agent(name=name)
        except gexc.NotFound:
            return None

    def create(self, parent: str, agent_id: str, agent):
        return self._client.create_data_agent_sync(parent=parent, data_agent_id=agent_id, data_agent=agent)

    def update(self, agent, update_paths: Iterable[str]):
        from google.protobuf import field_mask_pb2

        return self._client.update_data_agent_sync(
            data_agent=agent, update_mask=field_mask_pb2.FieldMask(paths=list(update_paths))
        )


def sync_agents(
    harness: HarnessConfig, client: AgentClient, project: str, configs=None, log=print, stage: str | None = None, glossary_terms=None
) -> dict[str, str]:
    """構成ごとのデータエージェントを作る・直す（何度流してもよい）。構成 → created / updated / unchanged / skipped。

    stage が kc_import のときは、用語集を写した別のエージェント（ID の末尾 -kci）を揃える。
    """
    result = {}
    for config in [c.upper() for c in (configs or harness.configs)]:
        if config not in harness.configs:
            raise ValueError(f"harness.yaml に構成 {config} がない")
        if not harness.configs[config].has_layer:
            if configs:  # 明示した構成の公開層が空なのは設定の誤り
                raise ValueError(f"{config} の公開層（tables / property_graphs）が未設定")
            result[config] = "skipped"
            log(f"SKIP {config}: 公開層が未設定")
            continue
        desired = build_agent(harness, config, project, stage, glossary_terms)
        current = client.get(agent_name(harness, config, project, stage))
        if current is None:
            client.create(parent_of(harness, project), agent_id(harness, config, stage), desired)
            result[config] = "created"
        elif [context_summary(c) for c in _contexts(current)] != [context_summary(c) for c in _contexts(desired)]:
            client.update(desired, AGENT_UPDATE_PATHS)
            result[config] = "updated"
        else:
            result[config] = "unchanged"
        log(f"{result[config]:9} {agent_name(harness, config, project, stage)}")
    return result


class AgentMismatch(RuntimeError):
    """データエージェントがない、または中身が harness.yaml と違う。"""


def verify_agent(
    harness: HarnessConfig, client: AgentClient, config: str, project: str, stage: str | None = None, glossary_terms=None
) -> str:
    """試行の前に、エージェントの published context が harness.yaml の公開層どおりかを確かめる。

    C0 のエージェントに Graph が入っている、用語集が足されている、などの取り違えをここで止める。
    """
    name = agent_name(harness, config, project, stage)
    sync_cmd = "dbt-gcp-eval agents-sync" + (f" --stage {stage}" if imports_glossary(stage) else "")
    current = client.get(name)
    if current is None:
        raise AgentMismatch(f"データエージェント {name} がない。先に `{sync_cmd}` を流してください")
    want = context_summary(build_agent_context(harness, config, project, glossary_terms if imports_glossary(stage) else None))
    got = context_summary(_contexts(current)[0])
    if want != got:
        diff = {k: (got.get(k), want[k]) for k in want if got.get(k) != want[k]}
        raise AgentMismatch(
            f"データエージェント {name} の中身が harness.yaml と違う（項目: (今, あるべき) = {diff}）。"
            f"`{sync_cmd}` で直してから流してください"
        )
    return name


# --- chat のリクエスト ------------------------------------------------------------


def build_request(harness: HarnessConfig, config: str, question_id: str, project: str, stage: str | None = None):
    """データエージェント（published context）に、問いの文（text_user）と結果の列だけを送るリクエスト。"""
    from google.cloud import geminidataanalytics as gda

    prompt = harness.prompts[question_id]
    request = gda.ChatRequest(
        parent=parent_of(harness, project),
        data_agent_context=gda.DataAgentContext(
            data_agent=agent_name(harness, config, project, stage),
            context_version=gda.DataAgentContext.ContextVersion.PUBLISHED,
        ),
        messages=[gda.Message(user_message=gda.UserMessage(text=prompt.render(harness.prompt_template)))],
    )
    if harness.model:
        request.model = gda.ChatRequest.Model[harness.model]
    if harness.thinking_mode:
        request.thinking_mode = gda.ChatRequest.ThinkingMode[harness.thinking_mode]
    return request


def request_to_dict(request) -> dict[str, Any]:
    from google.cloud import geminidataanalytics as gda

    return gda.ChatRequest.to_dict(request, use_integers_for_enums=False)


def agent_to_dict(agent) -> dict[str, Any]:
    from google.cloud import geminidataanalytics as gda

    return gda.DataAgent.to_dict(agent, use_integers_for_enums=False)


# --- API の呼び出し ---------------------------------------------------------------


class ChatClient(Protocol):
    def chat(self, request, timeout: float) -> list[dict[str, Any]]:
        """chat を呼び、応答の Message を dict（snake_case）のリストで返す。"""
        ...


class GeminiChatClient:
    """google-cloud-geminidataanalytics の DataChatServiceClient（v1）で動く本物。認証は ADC。"""

    def __init__(self, location: str = "global", credentials=None) -> None:
        from google.cloud import geminidataanalytics as gda

        self._gda = gda
        self._client = gda.DataChatServiceClient(client_options=_client_options(location), credentials=credentials)

    def chat(self, request, timeout: float) -> list[dict[str, Any]]:
        to_dict = self._gda.Message.to_dict
        return consume_stream(
            lambda: self._client.chat(request=request, timeout=timeout),
            lambda m: to_dict(m, use_integers_for_enums=False),
            deadline_s=timeout + STREAM_GRACE_S,
        )


# gRPC の deadline（timeout）があっても、接続が切れたあと応答のストリームを待ち続けて止まったことがある
# （26 回目のあと約3時間。ソケットは CLOSE_WAIT のまま）。ストリームは別のスレッドで読み、
# timeout + この秒数で終わらなければ打ち切って API の失敗として扱う（記録せず、次の実行でやり直す）
STREAM_GRACE_S = 60.0


class StreamStalled(TimeoutError):
    pass


def consume_stream(open_stream, convert, deadline_s: float) -> list[Any]:
    """open_stream() のストリームを別スレッドで最後まで読み、deadline_s 秒で終わらなければ StreamStalled を出す。"""
    out: list[Any] = []
    box: dict[str, Any] = {}

    def worker():
        try:
            stream = open_stream()
            box["stream"] = stream
            for m in stream:
                out.append(convert(m))
        except BaseException as e:  # 呼び出し元のスレッドで出し直す
            box["error"] = e

    t = threading.Thread(target=worker, name="chat-stream", daemon=True)
    t.start()
    t.join(deadline_s)
    if t.is_alive():
        cancel = getattr(box.get("stream"), "cancel", None)
        if cancel:
            try:
                cancel()
            except Exception:
                pass
        raise StreamStalled(f"応答のストリームが {deadline_s:.0f} 秒で終わらない（{len(out)} 件まで受け取った）")
    if "error" in box:
        raise box["error"]
    return out


def _client_options(location: str):
    if not location or location == "global":
        return None
    from google.api_core import client_options

    return client_options.ClientOptions(api_endpoint=_regional_endpoint(location))


def _regional_endpoint(location: str) -> str:
    # build-agent-sdk のドキュメントの決まり（global 以外）
    if "-" in location:
        return f"geminidataanalytics-{location}.googleapis.com"
    return f"geminidataanalytics.{location}.rep.googleapis.com"


def _get(d: dict, *names):
    for n in names:
        if isinstance(d, dict) and d.get(n):
            return d[n]
    return None


def extract_generated_sql(messages: Iterable[dict[str, Any]]) -> str | None:
    """応答の中の最後の generated_sql（作り直したときは最後のものが実行された SQL）。"""
    sql = None
    for m in messages:
        data = _get(_get(m, "system_message", "systemMessage") or {}, "data")
        found = _get(data or {}, "generated_sql", "generatedSql")
        if found:
            sql = found
    return sql


def final_text(messages: Iterable[dict[str, Any]]) -> str:
    out = []
    for m in messages:
        text = _get(_get(m, "system_message", "systemMessage") or {}, "text")
        if text and _get(text, "text_type", "textType") == "FINAL_RESPONSE":
            out.extend(text.get("parts") or [])
    return "".join(out)


# --- ループ -----------------------------------------------------------------------


@dataclass
class RunSummary:
    stage: str = ""
    knowledge_catalog: KcState | None = None
    scored: list[dict[str, Any]] = field(default_factory=list)
    skipped: list[str] = field(default_factory=list)
    api_errors: list[tuple[str, str]] = field(default_factory=list)


def done_attempt_keys(scorer: Scorer) -> set[str]:
    sql = f"SELECT DISTINCT attempt_key FROM `{scorer.warehouse.project}.eval.attempts` WHERE answerer = 'gemini'"
    try:
        run = scorer.warehouse.run_query(sql)
    except QueryError as e:
        raise RuntimeError(f"eval.attempts を読めない（先に `dbt-gcp-eval init` を流す）: {e}") from e
    return {r[0] for r in run.result.rows}


def target_configs(harness: HarnessConfig, configs=None) -> list[str]:
    """回す構成。指定がなければ公開層のある構成だけ。"""
    if configs:
        return [c.upper() for c in configs]
    return [c for c, ctx in harness.configs.items() if ctx.has_layer]


def run_stage(
    harness: HarnessConfig,
    stage: str,
    chat_client: ChatClient,
    agent_client: AgentClient,
    kc_checker: KcChecker,
    scorer: Scorer,
    out_dir: Path = DEFAULT_OUT_DIR,
    configs=None,
    questions=None,
    trials=None,
    log=print,
    redo: bool = False,
) -> RunSummary:
    """1つの段階の未実施の試行を流し、生の応答を out/ に保存して採点する（eval.attempts に書く）。

    redo=True なら、eval.attempts にある試行も流し直す（問いの文を直したときなど）。同じ attempt_key の行が増え、
    集計（eval.accuracy）は scored_at が最新の行を使うので、流し直した結果に置き換わる。

    流す前に (1) Knowledge Catalog の状態が段階に合うか (2) エージェントが harness.yaml どおりか を確かめ、
    合わなければ1件も流さずに止める。
    """
    stage = stage.lower()
    if stage not in harness.stages:
        raise ValueError(f"段階は {', '.join(harness.stages)} のどれか: {stage}")
    project = scorer.warehouse.project
    kc = kc_checker.observe()
    require_stage_state(stage, STAGES[stage], kc)
    terms = None
    if imports_glossary(stage):
        terms = kc_checker.glossary_terms()
        if not terms:
            raise ValueError(f"段階 {stage} は業務用語集の用語を写すが、用語集 {kc.glossary} に用語がない")
    targets = target_configs(harness, configs)
    agents = {c: verify_agent(harness, agent_client, c, project, stage, terms) for c in targets}

    done = set() if redo else done_attempt_keys(scorer)
    summary = RunSummary(stage=stage, knowledge_catalog=kc)
    run_dir = Path(out_dir) / scorer.run_id
    for config in targets:
        for qid in [q.upper() for q in (questions or harness.questions)]:
            for trial in range(1, (trials or harness.trials) + 1):
                key = attempt_key(config, qid, "gemini", stage, trial)
                if key in done:
                    summary.skipped.append(key)
                    continue
                request = build_request(harness, config, qid, project, stage)
                started = dt.datetime.now(dt.timezone.utc)
                t0 = time.monotonic()
                error = None
                messages: list[dict[str, Any]] = []
                try:
                    messages = chat_client.chat(request, timeout=harness.timeout_s)
                except Exception as e:  # API の失敗は採点しない（次の実行でやり直す）
                    error = f"{type(e).__name__}: {e}"
                raw_path = run_dir / config / qid / f"{stage}_{trial}.json"
                raw_path.parent.mkdir(parents=True, exist_ok=True)
                raw = {
                    "attempt_key": key,
                    "started_at": started.isoformat(),
                    "elapsed_s": round(time.monotonic() - t0, 3),
                    "stage": stage,
                    "knowledge_catalog": kc.to_dict(),
                    "data_agent": agents[config],
                    "request": request_to_dict(request),
                    "messages": messages,
                    "error": error,
                }
                raw_path.write_text(json.dumps(raw, ensure_ascii=False, indent=2, default=str), encoding="utf-8")

                if error:
                    summary.api_errors.append((key, error))
                    log(f"ERR {key}  {error}")
                    continue
                try:
                    source = str(raw_path.resolve().relative_to(EVAL_DIR))
                except ValueError:
                    source = str(raw_path)
                attempt = Attempt(config, qid, trial, stage, "gemini", extract_generated_sql(messages) or "", source)
                row = scorer.record(attempt)
                done.add(key)
                summary.scored.append(row)
                mark = "MIX" if row.get("contaminated") else ("OK" if row["correct"] else "NG")
                mix = f"  混入: {', '.join(row['contamination_refs'])}" if row.get("contaminated") else ""
                log(f"{mark} {key}  {row['reason']}{mix}")
    return summary
