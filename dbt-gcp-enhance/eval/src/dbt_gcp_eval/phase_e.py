"""フェーズ E（機能別に効果を測る。cafenoctua/notes#155）の試行。

フェーズ A〜D の gemini-run は「構成 × Knowledge Catalog の段階」でエージェントを分けていた。
フェーズ E は1つの要因だけを変えたエージェント（バリアント）を作り、同じ問いを流して比べる。

- バリアントは specs/phase_e.yaml の variants に書く。中身は、渡すテーブル・Graph、定義の置き場（なし /
  system instruction / 用語集 / 列の description だけ）、system instruction に足す文
- 定義の文は specs/glossary_terms.yaml（Knowledge Catalog の業務用語集を書き出したもの）を使う。
  どの置き場でも同じ文になるので、置き場だけを比べられる（E3）
- eval.attempts には context_stage = バリアントの ID で書く。config は採点の正解と混入の判定に使う構成
- 混入の判定は、バリアントで渡したテーブル・Graph を「使ってよいもの」にする
"""

from __future__ import annotations

import datetime as dt
import json
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

from .contamination import AllowedSet, _qualify
from .gemini import (
    EVAL_DIR,
    DEFAULT_OUT_DIR,
    _client_options,
    _split_ref,
    extract_generated_sql,
    request_to_dict,
)
from .scoring import Attempt, Scorer

SPECS_DIR = EVAL_DIR / "specs"
DEFAULT_PHASE_E_PATH = SPECS_DIR / "phase_e.yaml"
DEFAULT_GLOSSARY_PATH = SPECS_DIR / "glossary_terms.yaml"
DEFINITION_PLACES = ("none", "instruction", "glossary")


@dataclass(frozen=True)
class Variant:
    id: str
    config: str
    tables: tuple[str, ...] = ()
    property_graphs: tuple[str, ...] = ()
    measures: bool = False
    definitions: str = "none"  # none / instruction / glossary
    extra_instruction: str = ""
    note: str = ""


@dataclass(frozen=True)
class PhaseE:
    location: str
    agent_id_prefix: str
    system_instruction: str
    prompt_template: str
    trials: int
    model: str | None
    max_billed_bytes: int | None
    timeout_s: float
    variants: dict[str, Variant]
    experiments: dict[str, dict[str, Any]]
    prompts: dict[str, dict[str, Any]] = field(default_factory=dict)


def load_phase_e(path: Path | str = DEFAULT_PHASE_E_PATH) -> PhaseE:
    data = yaml.safe_load(Path(path).read_text(encoding="utf-8"))
    variants = {}
    for vid, v in (data.get("variants") or {}).items():
        d = v.get("definitions", "none")
        if d not in DEFINITION_PLACES:
            raise ValueError(f"{vid}: definitions は {DEFINITION_PLACES} のどれか: {d}")
        if not (v.get("tables") or v.get("property_graphs")):
            raise ValueError(f"{vid}: tables か property_graphs が要る")
        variants[vid] = Variant(
            vid, str(v["config"]).upper(), tuple(v.get("tables") or ()), tuple(v.get("property_graphs") or ()),
            bool(v.get("measures", bool(v.get("property_graphs")))), d, (v.get("extra_instruction") or "").strip(),
            v.get("note", ""),
        )
    return PhaseE(
        location=data.get("location", "global"),
        agent_id_prefix=data.get("agent_id_prefix", "dbt-gcp-e"),
        system_instruction=data["system_instruction"].strip(),
        prompt_template=data.get("prompt_template", "{text_user}\n\n結果の列: {columns}"),
        trials=int(data.get("trials", 5)),
        model=data.get("model"),
        max_billed_bytes=data.get("max_billed_bytes"),
        timeout_s=float(data.get("timeout_s", 300)),
        variants=variants,
        experiments=data.get("experiments") or {},
        prompts={k.upper(): v for k, v in ((yaml.safe_load((SPECS_DIR / "prompts_ja.yaml").read_text(encoding="utf-8")) or {}).get("questions") or {}).items()},
    )


def load_glossary(path: Path | str = DEFAULT_GLOSSARY_PATH) -> list[dict[str, str]]:
    return (yaml.safe_load(Path(path).read_text(encoding="utf-8")) or {}).get("terms") or []


def definitions_text(terms: list[dict[str, str]]) -> str:
    """system instruction に置くときの定義の文。用語集の用語名と説明を、そのまま並べる。"""
    return "業務用語の定義:\n" + "\n".join(f"- {t['display_name']}: {t['description']}" for t in terms)


def agent_id(pe: PhaseE, v: Variant) -> str:
    return f"{pe.agent_id_prefix}-{v.id.replace('_', '-').lower()}"


def allowed_for(v: Variant, project: str) -> dict[str, AllowedSet]:
    return {v.config: AllowedSet(
        tables=frozenset(_qualify(t, project) for t in v.tables),
        property_graphs=frozenset(_qualify(g, project) for g in v.property_graphs),
        measures=v.measures,
    )}


def build_agent(pe: PhaseE, v: Variant, project: str, terms: list[dict[str, str]]):
    from google.cloud import geminidataanalytics as gda

    instruction = pe.system_instruction
    if v.extra_instruction:
        instruction += "\n" + v.extra_instruction
    if v.definitions == "instruction":
        instruction += "\n\n" + definitions_text(terms)
    ctx = gda.Context()
    ctx.system_instruction = instruction
    ctx.datasource_references.bq.table_references = [
        gda.BigQueryTableReference(project_id=p, dataset_id=d, table_id=t)
        for p, d, t in (_split_ref(r, project) for r in v.tables)
    ]
    ctx.datasource_references.bq.property_graph_references = [
        gda.BigQueryPropertyGraphReference(project_id=p, dataset_id=d, property_graph_id=g)
        for p, d, g in (_split_ref(r, project) for r in v.property_graphs)
    ]
    if pe.max_billed_bytes:
        ctx.options.datasource.big_query_max_billed_bytes = int(pe.max_billed_bytes)
    if v.definitions == "glossary":
        ctx.glossary_terms = [gda.GlossaryTerm(display_name=t["display_name"], description=t["description"]) for t in terms]
    agent = gda.DataAgent()
    agent.description = f"phase E variant {v.id}"
    agent.data_analytics_agent.staging_context = ctx
    agent.data_analytics_agent.published_context = ctx
    return agent


class Runner:
    def __init__(self, pe: PhaseE, project: str, credentials=None, log=print) -> None:
        from google.cloud import geminidataanalytics as gda

        self.pe, self.project, self.log, self.gda = pe, project, log, gda
        opts = _client_options(pe.location)
        self.agents = gda.DataAgentServiceClient(client_options=opts, credentials=credentials)
        self.chat_client = gda.DataChatServiceClient(client_options=opts, credentials=credentials)

    def parent(self) -> str:
        return f"projects/{self.project}/locations/{self.pe.location}"

    def sync(self, v: Variant, terms) -> str:
        from google.api_core import exceptions as gexc
        from google.protobuf import field_mask_pb2

        name = f"{self.parent()}/dataAgents/{agent_id(self.pe, v)}"
        agent = build_agent(self.pe, v, self.project, terms)
        try:
            self.agents.get_data_agent(name=name)
        except gexc.NotFound:
            self.agents.create_data_agent_sync(parent=self.parent(), data_agent_id=agent_id(self.pe, v), data_agent=agent)
            self.log(f"created   {name}")
            return name
        agent.name = name
        self.agents.update_data_agent_sync(
            data_agent=agent,
            update_mask=field_mask_pb2.FieldMask(paths=["description", "data_analytics_agent.staging_context", "data_analytics_agent.published_context"]),
        )
        self.log(f"updated   {name}")
        return name

    def chat(self, agent_name: str, qid: str) -> tuple[Any, list[dict[str, Any]]]:
        from .gemini import STREAM_GRACE_S, consume_stream

        gda = self.gda
        p = self.pe.prompts[qid]
        text = self.pe.prompt_template.format(text_user=p["text_user"].strip(), columns=", ".join(p["output_columns"]))
        req = gda.ChatRequest(
            parent=self.parent(),
            data_agent_context=gda.DataAgentContext(data_agent=agent_name, context_version=gda.DataAgentContext.ContextVersion.PUBLISHED),
            messages=[gda.Message(user_message=gda.UserMessage(text=text))],
        )
        if self.pe.model:
            req.model = gda.ChatRequest.Model[self.pe.model]
        msgs = consume_stream(
            lambda: self.chat_client.chat(request=req, timeout=self.pe.timeout_s),
            lambda m: gda.Message.to_dict(m, use_integers_for_enums=False),
            deadline_s=self.pe.timeout_s + STREAM_GRACE_S,
        )
        return req, msgs


def done_keys(scorer: Scorer) -> set[str]:
    rows = scorer.warehouse.run_query(
        f"SELECT DISTINCT attempt_key FROM `{scorer.warehouse.project}.eval.attempts` WHERE STARTS_WITH(context_stage, 'e')"
    ).result
    return {r[0] for r in rows.rows}


def run(
    pe: PhaseE, warehouse, project: str, experiment: str, variants=None, questions=None, trials=None,
    credentials=None, out_dir: Path = DEFAULT_OUT_DIR, log=print, run_id: str | None = None,
) -> list[dict[str, Any]]:
    exp = pe.experiments[experiment]
    vids = variants or exp["variants"]
    qids = [q.upper() for q in (questions or exp["questions"])]
    terms = load_glossary()
    runner = Runner(pe, project, credentials, log)
    rows: list[dict[str, Any]] = []
    base = Scorer(warehouse, run_id=run_id, allowed={})
    done = done_keys(base)
    run_dir = Path(out_dir) / base.run_id
    for vid in vids:
        v = pe.variants[vid]
        name = runner.sync(v, terms)
        scorer = Scorer(warehouse, specs=base.specs, run_id=base.run_id, allowed=allowed_for(v, project))
        for qid in qids:
            for trial in range(1, (trials or pe.trials) + 1):
                attempt_proto = Attempt(v.config, qid, trial, v.id, "gemini", "", "")
                if attempt_proto.key in done:
                    continue
                t0 = time.monotonic()
                for wait in (30, 60, 120, 240, None):  # 429（1分あたりの上限）は待ってやり直す
                    try:
                        req, msgs = runner.chat(name, qid)
                        error = None
                    except Exception as e:  # 失敗は採点しない（次の実行でやり直す）
                        req, msgs, error = None, [], f"{type(e).__name__}: {e}"
                        if "ResourceExhausted" in error and wait:
                            time.sleep(wait)
                            continue
                    break
                raw_path = run_dir / v.id / qid / f"{trial}.json"
                raw_path.parent.mkdir(parents=True, exist_ok=True)
                raw_path.write_text(json.dumps({
                    "attempt_key": attempt_proto.key, "variant": v.id, "data_agent": name,
                    "started_at": dt.datetime.now(dt.timezone.utc).isoformat(), "elapsed_s": round(time.monotonic() - t0, 3),
                    "request": request_to_dict(req) if req is not None else None, "messages": msgs, "error": error,
                }, ensure_ascii=False, indent=2, default=str), encoding="utf-8")
                if error:
                    log(f"ERR {attempt_proto.key}  {error}")
                    continue
                try:
                    source = str(raw_path.resolve().relative_to(EVAL_DIR))
                except ValueError:
                    source = str(raw_path)
                row = scorer.record(Attempt(v.config, qid, trial, v.id, "gemini", extract_generated_sql(msgs) or "", source))
                rows.append(row)
                mark = "MIX" if row.get("contaminated") else ("OK" if row["correct"] else "NG")
                log(f"{mark} {attempt_proto.key}  {str(row['reason'])[:120]}")
    return rows
