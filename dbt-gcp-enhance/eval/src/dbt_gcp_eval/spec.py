"""問いごとの照合の決めごと（specs/questions.yaml）を読む。"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

import yaml

# X1〜X5 はフェーズ C（複雑な問い。scripts/data/60_truth_phase_c.sql）
QUESTION_IDS = ("K1", "K2", "G1", "G2", "T1", "T2", "R1", "R2", "X1", "X2", "X3", "X4", "X5", "D1", "D2", "D3", "D4", "F1", "F2", "F3", "F4", "F5", "F6", "H1", "H2", "H3", "H4", "H5", "H6", "P1", "P2", "P3", "N1", "N2", "N3", "N4", "N5", "N6", "N7", "N8", "N9", "N10", "N11", "N12")
CONFIG_IDS = ("C0", "C1", "C2", "C3", "C4")

DEFAULT_SPEC_PATH = Path(__file__).resolve().parents[2] / "specs" / "questions.yaml"


@dataclass(frozen=True)
class Tolerance:
    abs: float = 0.0
    rel: float = 0.0

    def allows(self, diff: float, truth: float) -> bool:
        return diff <= max(self.abs, self.rel * abs(truth))


@dataclass(frozen=True)
class QuestionSpec:
    question_id: str
    truth_table: str
    keys: tuple[str, ...]
    values: tuple[str, ...]
    optional: tuple[str, ...] = ()
    ordered: bool = False
    rank_column: str | None = None
    tie_column: str | None = None
    default_tolerance: Tolerance = field(default_factory=Tolerance)
    tolerances: dict[str, Tolerance] = field(default_factory=dict)
    aliases: dict[str, tuple[str, ...]] = field(default_factory=dict)

    def tolerance_for(self, column: str) -> Tolerance:
        return self.tolerances.get(column, self.default_tolerance)


@dataclass(frozen=True)
class SpecSet:
    version: int
    questions: dict[str, QuestionSpec]

    def get(self, question_id: str) -> QuestionSpec:
        qid = question_id.upper()
        if qid not in self.questions:
            raise KeyError(f"照合の決めごとがない問い: {question_id}")
        return self.questions[qid]


def _tolerance(raw: dict | None, base: Tolerance) -> Tolerance:
    if not raw:
        return base
    return Tolerance(abs=float(raw.get("abs", base.abs)), rel=float(raw.get("rel", base.rel)))


def _cols(raw) -> tuple[str, ...]:
    return tuple(str(c).lower() for c in (raw or []))


def load_specs(path: Path | str = DEFAULT_SPEC_PATH) -> SpecSet:
    data = yaml.safe_load(Path(path).read_text(encoding="utf-8"))
    default_tol = _tolerance((data.get("defaults") or {}).get("tolerance"), Tolerance())
    questions: dict[str, QuestionSpec] = {}
    for qid, q in (data.get("questions") or {}).items():
        columns = q.get("columns") or {}
        tolerances = {
            name.lower(): _tolerance(c.get("tolerance"), default_tol)
            for name, c in columns.items()
            if c and c.get("tolerance")
        }
        aliases = {
            name.lower(): _cols(c.get("aliases"))
            for name, c in columns.items()
            if c and c.get("aliases")
        }
        spec = QuestionSpec(
            question_id=qid.upper(),
            truth_table=q["truth_table"],
            keys=_cols(q.get("keys")),
            values=_cols(q.get("values")),
            optional=_cols(q.get("optional")),
            ordered=bool(q.get("ordered", False)),
            rank_column=(q.get("rank_column") or None) and q["rank_column"].lower(),
            tie_column=(q.get("tie_column") or None) and q["tie_column"].lower(),
            default_tolerance=default_tol,
            tolerances=tolerances,
            aliases=aliases,
        )
        if not spec.values:
            raise ValueError(f"{qid}: values が空")
        questions[spec.question_id] = spec
    return SpecSet(version=int(data.get("version", 1)), questions=questions)
