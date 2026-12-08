"""1回の回答を採点し、eval.attempts の1行を作って書く。"""

from __future__ import annotations

import datetime as dt
import hashlib
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .compare import ResultTable, compare, result_hash
from .spec import CONFIG_IDS, QUESTION_IDS, SpecSet, load_specs
from .sql_metrics import measure
from .warehouse import QueryError, Warehouse

ANSWERERS = ("human", "mf", "gemini")
GEMINI_STAGES = ("kc_off", "kc_on")
STAGES = (*GEMINI_STAGES, "n/a")
ATTEMPTS_TABLE = "eval.attempts"
DDL_PATH = Path(__file__).resolve().parents[2] / "ddl" / "attempts.sql"


@dataclass(frozen=True)
class Attempt:
    config: str
    question_id: str
    trial: int
    context_stage: str
    answerer: str
    sql_text: str
    source_path: str | None = None

    def __post_init__(self) -> None:
        object.__setattr__(self, "config", self.config.upper())
        object.__setattr__(self, "question_id", self.question_id.upper())
        object.__setattr__(self, "answerer", self.answerer.lower())
        object.__setattr__(self, "context_stage", self.context_stage.lower())
        validate(self)

    @property
    def key(self) -> str:
        return attempt_key(self.config, self.question_id, self.answerer, self.context_stage, self.trial)


def attempt_key(config: str, question_id: str, answerer: str, stage: str, trial: int) -> str:
    return f"{config.upper()}/{question_id.upper()}/{answerer.lower()}/{stage.lower()}/{trial}"


def validate(a: Attempt) -> None:
    if a.config not in CONFIG_IDS:
        raise ValueError(f"構成は {', '.join(CONFIG_IDS)} のどれか: {a.config}")
    if a.question_id not in QUESTION_IDS:
        raise ValueError(f"問いは {', '.join(QUESTION_IDS)} のどれか: {a.question_id}")
    if a.answerer not in ANSWERERS:
        raise ValueError(f"回答者は {', '.join(ANSWERERS)} のどれか: {a.answerer}")
    if a.trial < 1:
        raise ValueError(f"試行の番号は1以上: {a.trial}")
    if a.answerer == "gemini" and a.context_stage not in GEMINI_STAGES:
        raise ValueError(f"gemini の段階は {' か '.join(GEMINI_STAGES)}: {a.context_stage}")
    if a.answerer != "gemini" and a.context_stage != "n/a":
        raise ValueError(f"{a.answerer} の段階は n/a: {a.context_stage}")


def render_sql(sql: str, project: str) -> str:
    """scripts/data と同じく `${PROJECT_ID}` をプロジェクト ID に置き換える。"""
    return sql.replace("${PROJECT_ID}", project)


class Scorer:
    def __init__(self, warehouse: Warehouse, specs: SpecSet | None = None, run_id: str | None = None) -> None:
        self.warehouse = warehouse
        self.specs = specs or load_specs()
        self.run_id = run_id or uuid.uuid4().hex[:12]
        self._truth: dict[str, ResultTable] = {}

    def truth(self, question_id: str) -> ResultTable:
        spec = self.specs.get(question_id)
        if spec.question_id not in self._truth:
            sql = f"SELECT * FROM `{self.warehouse.project}.truth.{spec.truth_table}`"
            self._truth[spec.question_id] = self.warehouse.run_query(sql).result
        return self._truth[spec.question_id]

    def score(self, attempt: Attempt, now: dt.datetime | None = None) -> dict[str, Any]:
        """採点して eval.attempts の1行（dict）を返す。書き込みはしない。"""
        spec = self.specs.get(attempt.question_id)
        sql = attempt.sql_text or ""
        metrics = measure(sql) if sql.strip() else None
        row: dict[str, Any] = {
            "attempt_key": attempt.key,
            "run_id": self.run_id,
            "scored_at": (now or dt.datetime.now(dt.timezone.utc)).isoformat(),
            "config": attempt.config,
            "question_id": attempt.question_id,
            "trial": attempt.trial,
            "context_stage": attempt.context_stage,
            "answerer": attempt.answerer,
            "sql_text": sql,
            "sql_sha256": hashlib.sha256(sql.encode("utf-8")).hexdigest() if sql else None,
            "correct": False,
            "reason": None,
            "error": None,
            "line_count": metrics.line_count if metrics else None,
            "join_count": metrics.join_count if metrics else None,
            "cte_count": metrics.cte_count if metrics else None,
            "parse_error": metrics.parse_error if metrics else None,
            "bytes_processed": None,
            "bytes_billed": None,
            "slot_ms": None,
            "job_id": None,
            "result_row_count": None,
            "result_hash": None,
            "spec_version": self.specs.version,
            "source_path": attempt.source_path,
        }
        if not sql.strip():
            row["reason"] = "SQL がない"
            return row

        truth = self.truth(attempt.question_id)
        try:
            run = self.warehouse.run_query(render_sql(sql, self.warehouse.project))
        except QueryError as e:
            row["reason"] = "クエリが失敗した"
            row["error"] = str(e)[:10000]
            return row

        result = compare(spec, run.result, truth)
        row.update(
            correct=result.correct,
            reason=result.reason,
            bytes_processed=run.bytes_processed,
            bytes_billed=run.bytes_billed,
            slot_ms=run.slot_ms,
            job_id=run.job_id,
            result_row_count=len(run.result.rows),
            result_hash=result_hash(run.result),
        )
        return row

    def record(self, attempt: Attempt) -> dict[str, Any]:
        """採点して eval.attempts に1行書く。"""
        row = self.score(attempt)
        self.warehouse.insert_rows(ATTEMPTS_TABLE, [row])
        return row

    def init_tables(self) -> None:
        """eval.attempts を作る（なければ）。データセットは作らない。"""
        self.warehouse.run_query(render_sql(DDL_PATH.read_text(encoding="utf-8"), self.warehouse.project))
