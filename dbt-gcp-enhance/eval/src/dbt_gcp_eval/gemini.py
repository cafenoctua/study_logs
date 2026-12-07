"""Conversational Analytics API（geminidataanalytics）の stateless chat で Gemini に解かせる。

- 構成ごとに、公開層（Mart と Graph。C2 は Graph と履歴 view）だけを inline context で渡す
- コンテキストの段階 (a) スキーマだけ / (b) dbt docs + Knowledge Catalog を harness.yaml で切り替える
- 応答の DataMessage.generated_sql を U1 の採点に渡す
"""

from __future__ import annotations

import datetime as dt
import json
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable, Protocol

import yaml

from .scoring import Attempt, Scorer, attempt_key
from .spec import CONFIG_IDS, QUESTION_IDS
from .warehouse import QueryError

EVAL_DIR = Path(__file__).resolve().parents[2]
DEFAULT_HARNESS_PATH = EVAL_DIR / "harness.yaml"
DEFAULT_PROMPTS_PATH = EVAL_DIR / "specs" / "prompts_ja.yaml"
DEFAULT_OUT_DIR = EVAL_DIR / "out"

DESCRIPTION_SOURCES = ("none", "bigquery", "dbt_manifest")


# --- 設定 -----------------------------------------------------------------------


@dataclass(frozen=True)
class Prompt:
    question_id: str
    text: str
    output_columns: tuple[str, ...]

    def render(self, template: str) -> str:
        return template.format(text=self.text.strip(), columns=", ".join(self.output_columns))


@dataclass(frozen=True)
class ConfigContext:
    """構成ごとに渡す公開層。テーブルは `dataset.table`、Graph は `dataset.graph`。"""

    config: str
    tables: tuple[str, ...] = ()
    property_graphs: tuple[str, ...] = ()


@dataclass(frozen=True)
class StageSpec:
    """コンテキストの段階。

    descriptions:
      - none: 何も足さない（BigQuery に書かれた説明は API 側が読む可能性がある → README の注意）
      - bigquery: persist_docs で BigQuery に書いた説明に任せる（inline では足さない）
      - dbt_manifest: dbt の manifest.json の description を Schema.description / Field.description で渡す
    knowledge_catalog: 記録用。Knowledge Catalog への dbt の取り込みは dbt 側の作業で、リクエストは変わらない
    """

    stage: str
    descriptions: str = "none"
    dbt_manifest: str | None = None
    knowledge_catalog: bool = False
    system_instruction: str | None = None


@dataclass(frozen=True)
class HarnessConfig:
    location: str
    system_instruction: str
    prompt_template: str
    trials: int
    configs: dict[str, ConfigContext]
    stages: dict[str, StageSpec]
    questions: tuple[str, ...]
    prompts: dict[str, Prompt]
    max_billed_bytes: int | None = None
    timeout_s: float = 300.0
    model: str | None = None
    thinking_mode: str | None = None
    base_dir: Path = EVAL_DIR


def load_prompts(path: Path | str = DEFAULT_PROMPTS_PATH) -> dict[str, Prompt]:
    data = yaml.safe_load(Path(path).read_text(encoding="utf-8"))
    prompts = {}
    for qid, q in (data.get("questions") or {}).items():
        prompts[qid.upper()] = Prompt(qid.upper(), q["text"], tuple(q["output_columns"]))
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
    stages = {}
    for sid, s in (data.get("stages") or {}).items():
        sid = str(sid).lower()
        if sid not in ("a", "b"):
            raise ValueError(f"harness: 段階は a か b: {sid}")
        s = s or {}
        spec = StageSpec(
            stage=sid,
            descriptions=s.get("descriptions", "none"),
            dbt_manifest=s.get("dbt_manifest"),
            knowledge_catalog=bool(s.get("knowledge_catalog", False)),
            system_instruction=s.get("system_instruction"),
        )
        if spec.descriptions not in DESCRIPTION_SOURCES:
            raise ValueError(f"harness: descriptions は {DESCRIPTION_SOURCES} のどれか: {spec.descriptions}")
        stages[sid] = spec
    questions = tuple(q.upper() for q in (data.get("questions") or QUESTION_IDS))
    unknown = [q for q in questions if q not in QUESTION_IDS]
    if unknown:
        raise ValueError(f"harness: 知らない問い {unknown}")
    return HarnessConfig(
        location=data.get("location", "global"),
        system_instruction=data["system_instruction"],
        prompt_template=data.get("prompt_template", "{text}\n\n出力する列: {columns}"),
        trials=int(data.get("trials", 3)),
        configs=configs,
        stages=stages,
        questions=questions,
        prompts=load_prompts(prompts_path),
        max_billed_bytes=data.get("max_billed_bytes"),
        timeout_s=float(data.get("timeout_s", 300)),
        model=data.get("model"),
        thinking_mode=data.get("thinking_mode"),
        base_dir=path.resolve().parent,
    )


# --- dbt の description ---------------------------------------------------------


@dataclass(frozen=True)
class TableDocs:
    description: str
    columns: tuple[tuple[str, str], ...] = ()


def load_dbt_docs(manifest_path: Path | str) -> dict[tuple[str, str], TableDocs]:
    """dbt の manifest.json から (dataset, table) → description を作る。"""
    manifest = json.loads(Path(manifest_path).read_text(encoding="utf-8"))
    docs: dict[tuple[str, str], TableDocs] = {}
    for node in (manifest.get("nodes") or {}).values():
        if node.get("resource_type") not in ("model", "snapshot", "seed"):
            continue
        table = node.get("alias") or node.get("name")
        cols = tuple(
            (c.get("name") or name, c.get("description") or "")
            for name, c in (node.get("columns") or {}).items()
            if c.get("description")
        )
        docs[(node.get("schema", "").lower(), table.lower())] = TableDocs(node.get("description") or "", cols)
    return docs


# --- リクエストを組む -----------------------------------------------------------


def _split_ref(ref: str, project: str) -> tuple[str, str, str]:
    parts = ref.split(".")
    if len(parts) == 2:
        return project, parts[0], parts[1]
    if len(parts) == 3:
        return parts[0], parts[1], parts[2]
    raise ValueError(f"`dataset.name` か `project.dataset.name` で書く: {ref}")


def build_context(harness: HarnessConfig, config: str, stage: str, project: str, dbt_docs=None):
    from google.cloud import geminidataanalytics as gda

    ctx_cfg = harness.configs.get(config)
    if ctx_cfg is None:
        raise ValueError(f"harness.yaml に構成 {config} がない")
    if not ctx_cfg.tables and not ctx_cfg.property_graphs:
        raise ValueError(f"{config} の公開層（tables / property_graphs）が未設定")
    stage_spec = harness.stages[stage]

    table_refs = []
    for ref in ctx_cfg.tables:
        p, d, t = _split_ref(ref, project)
        tr = gda.BigQueryTableReference(project_id=p, dataset_id=d, table_id=t)
        if stage_spec.descriptions == "dbt_manifest" and dbt_docs is not None:
            doc = dbt_docs.get((d.lower(), t.lower()))
            if doc:
                tr.schema = gda.Schema(
                    description=doc.description,
                    fields=[gda.Field(name=n, description=desc) for n, desc in doc.columns],
                )
        table_refs.append(tr)
    graph_refs = []
    for ref in ctx_cfg.property_graphs:
        p, d, g = _split_ref(ref, project)
        graph_refs.append(gda.BigQueryPropertyGraphReference(project_id=p, dataset_id=d, property_graph_id=g))

    ctx = gda.Context()
    ctx.system_instruction = stage_spec.system_instruction or harness.system_instruction
    ctx.datasource_references.bq.table_references = table_refs
    ctx.datasource_references.bq.property_graph_references = graph_refs
    if harness.max_billed_bytes:
        ctx.options.datasource.big_query_max_billed_bytes = int(harness.max_billed_bytes)
    return ctx


def build_request(harness: HarnessConfig, config: str, question_id: str, stage: str, project: str, dbt_docs=None):
    from google.cloud import geminidataanalytics as gda

    prompt = harness.prompts[question_id]
    request = gda.ChatRequest(
        parent=f"projects/{project}/locations/{harness.location}",
        inline_context=build_context(harness, config, stage, project, dbt_docs),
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


# --- API の呼び出し ---------------------------------------------------------------


class ChatClient(Protocol):
    def chat(self, request, timeout: float) -> list[dict[str, Any]]:
        """stateless chat を呼び、応答の Message を dict（snake_case）のリストで返す。"""
        ...


class GeminiChatClient:
    """google-cloud-geminidataanalytics の DataChatServiceClient で動く本物。認証は ADC。"""

    def __init__(self, location: str = "global") -> None:
        from google.api_core import client_options
        from google.cloud import geminidataanalytics as gda

        self._gda = gda
        opts = None
        if location and location != "global":
            opts = client_options.ClientOptions(api_endpoint=_regional_endpoint(location))
        self._client = gda.DataChatServiceClient(client_options=opts)

    def chat(self, request, timeout: float) -> list[dict[str, Any]]:
        stream = self._client.chat(request=request, timeout=timeout)
        return [self._gda.Message.to_dict(m, use_integers_for_enums=False) for m in stream]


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


def plan(harness: HarnessConfig, configs=None, questions=None, stages=None, trials=None):
    """(構成, 問い, 段階, 試行) を順に返す。"""
    for config in configs or list(harness.configs):
        for qid in questions or harness.questions:
            for stage in stages or list(harness.stages):
                for trial in range(1, (trials or harness.trials) + 1):
                    yield config.upper(), qid.upper(), stage.lower(), trial


def run_loop(
    harness: HarnessConfig,
    client: ChatClient,
    scorer: Scorer,
    out_dir: Path = DEFAULT_OUT_DIR,
    configs=None,
    questions=None,
    stages=None,
    trials=None,
    log=print,
) -> RunSummary:
    """未実施の試行だけを流し、生の応答を out/ に保存して採点する（eval.attempts に書く）。"""
    project = scorer.warehouse.project
    done = done_attempt_keys(scorer)
    docs_cache: dict[str, Any] = {}
    summary = RunSummary()
    run_dir = Path(out_dir) / scorer.run_id

    for config, qid, stage, trial in plan(harness, configs, questions, stages, trials):
        key = attempt_key(config, qid, "gemini", stage, trial)
        if key in done:
            summary.skipped.append(key)
            continue
        stage_spec = harness.stages[stage]
        dbt_docs = None
        if stage_spec.descriptions == "dbt_manifest":
            if not stage_spec.dbt_manifest:
                raise ValueError(f"段階 {stage}: dbt_manifest のパスが未設定")
            mpath = (harness.base_dir / stage_spec.dbt_manifest).resolve()
            if str(mpath) not in docs_cache:
                docs_cache[str(mpath)] = load_dbt_docs(mpath)
            dbt_docs = docs_cache[str(mpath)]

        request = build_request(harness, config, qid, stage, project, dbt_docs)
        started = dt.datetime.now(dt.timezone.utc)
        t0 = time.monotonic()
        error = None
        messages: list[dict[str, Any]] = []
        try:
            messages = client.chat(request, timeout=harness.timeout_s)
        except Exception as e:  # API の失敗は採点しない（次の実行でやり直す）
            error = f"{type(e).__name__}: {e}"
        raw_path = run_dir / config / qid / f"{stage}_{trial}.json"
        raw_path.parent.mkdir(parents=True, exist_ok=True)
        raw = {
            "attempt_key": key,
            "started_at": started.isoformat(),
            "elapsed_s": round(time.monotonic() - t0, 3),
            "stage": {"descriptions": stage_spec.descriptions, "knowledge_catalog": stage_spec.knowledge_catalog},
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
        log(f"{'OK' if row['correct'] else 'NG'} {key}  {row['reason']}")
    return summary
