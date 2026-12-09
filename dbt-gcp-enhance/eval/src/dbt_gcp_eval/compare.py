"""答えの結果と正解（truth）を、問いごとの決めごとに従って比べる。"""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import math
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from typing import Any, Sequence

from .spec import QuestionSpec

MAX_DETAILS = 5


@dataclass(frozen=True)
class ResultTable:
    """クエリ結果。列名と、列の順に並んだ値のタプル。"""

    columns: tuple[str, ...]
    rows: tuple[tuple[Any, ...], ...]

    @classmethod
    def of(cls, columns: Sequence[str], rows: Sequence[Sequence[Any]]) -> "ResultTable":
        return cls(tuple(columns), tuple(tuple(r) for r in rows))


@dataclass(frozen=True)
class Comparison:
    correct: bool
    reason: str


class SpecError(ValueError):
    """正解テーブルが決めごとに合わない（採点する側の誤り）。"""


# --- 値の正規化 ---------------------------------------------------------------


def normalize(value: Any) -> Any:
    """比べるための形にそろえる。数値は Decimal、日付・時刻は ISO 文字列。"""
    if value is None:
        return None
    if isinstance(value, bool):
        return value
    if isinstance(value, float):
        if math.isnan(value):
            return "NaN"
        if math.isinf(value):
            return "Infinity" if value > 0 else "-Infinity"
        return Decimal(repr(value))
    if isinstance(value, int):
        return Decimal(value)
    if isinstance(value, Decimal):
        return value
    if isinstance(value, dt.datetime):
        if value.tzinfo is not None:
            value = value.astimezone(dt.timezone.utc).replace(tzinfo=None)
        return value.isoformat()
    if isinstance(value, (dt.date, dt.time)):
        return value.isoformat()
    if isinstance(value, bytes):
        return value.hex()
    if isinstance(value, (list, tuple, dict)):
        return json.dumps(value, sort_keys=True, default=str, ensure_ascii=False)
    return value if isinstance(value, str) else str(value)


def _key_text(value: Any) -> str | None:
    """キーとして使う文字列。数値は値として比べる（1 と 1.0 と "1" は同じ）。"""
    v = normalize(value)
    if v is None:
        return None
    if isinstance(v, Decimal):
        return _decimal_text(v)
    if isinstance(v, str):
        try:
            d = Decimal(v)
        except InvalidOperation:
            return v
        return _decimal_text(d) if d.is_finite() else v
    return str(v)


def _decimal_text(d: Decimal) -> str:
    if d == 0:
        return "0"
    n = d.normalize()
    return format(n, "f")


def _show(value: Any) -> str:
    v = normalize(value)
    if v is None:
        return "NULL"
    if isinstance(v, Decimal):
        return _decimal_text(v)
    return str(v)


def values_match(answer: Any, truth: Any, tolerance) -> bool:
    a, t = normalize(answer), normalize(truth)
    if a is None or t is None:
        return a is None and t is None
    if isinstance(a, Decimal) and isinstance(t, Decimal):
        return tolerance.allows(float(abs(a - t)), float(t))
    if isinstance(a, bool) or isinstance(t, bool):
        return a == t
    if isinstance(a, Decimal) or isinstance(t, Decimal):
        # 片方だけ数値: 文字列の数値なら値として比べる
        try:
            ad, td = Decimal(str(a)), Decimal(str(t))
        except InvalidOperation:
            return False
        return tolerance.allows(float(abs(ad - td)), float(td))
    return a == t


# --- 列の解決 -----------------------------------------------------------------


def _column_index(columns: Sequence[str]) -> dict[str, int]:
    index: dict[str, int] = {}
    dup: list[str] = []
    for i, c in enumerate(columns):
        lc = c.lower()
        if lc in index:
            dup.append(lc)
        index[lc] = i
    if dup:
        raise _Mismatch(f"答えの列名が重複している: {', '.join(sorted(set(dup)))}")
    return index


class _Mismatch(Exception):
    pass


def _resolve(spec: QuestionSpec, answer_cols: Sequence[str], truth_cols: Sequence[str]):
    """決めごとの列 → (答えの列番号, 正解の列番号)。optional は答えにあるものだけ。"""
    a_idx = _column_index(answer_cols)
    try:
        t_idx = _column_index(truth_cols)
    except _Mismatch as e:
        raise SpecError(str(e)) from e

    def find_answer(col: str) -> int | None:
        for name in (col, *spec.aliases.get(col, ())):
            if name in a_idx:
                return a_idx[name]
        return None

    needed = [*spec.keys, *spec.values]
    extra = [c for c in (spec.rank_column, spec.tie_column) if c]
    missing_truth = [c for c in [*needed, *spec.optional, *extra] if c not in t_idx]
    if missing_truth:
        raise SpecError(f"正解テーブルに列がない: {', '.join(missing_truth)}")

    missing = [c for c in needed if find_answer(c) is None]
    if missing:
        raise _Mismatch(f"答えに列がない: {', '.join(missing)}")

    keys = [(c, find_answer(c), t_idx[c]) for c in spec.keys]
    compared = [(c, find_answer(c), t_idx[c]) for c in spec.values]
    compared += [(c, find_answer(c), t_idx[c]) for c in spec.optional if find_answer(c) is not None]
    return keys, compared, a_idx, t_idx


# --- 比較 ---------------------------------------------------------------------


def compare(spec: QuestionSpec, answer: ResultTable, truth: ResultTable) -> Comparison:
    try:
        keys, compared, a_idx, t_idx = _resolve(spec, answer.columns, truth.columns)
        if spec.ordered:
            details = _compare_ordered(spec, answer, truth, compared, a_idx, t_idx)
        elif keys:
            details = _compare_keyed(spec, answer, truth, keys, compared)
        else:
            details = _compare_bag(spec, answer.rows, truth.rows, compared, label="")
    except _Mismatch as e:
        return Comparison(False, str(e))
    if details:
        return Comparison(False, "; ".join(details[:MAX_DETAILS]) + (" ..." if len(details) > MAX_DETAILS else ""))
    return Comparison(True, "ok")


def _row_diffs(spec, a_row, t_row, compared, label: str) -> list[str]:
    out = []
    for col, ai, ti in compared:
        if not values_match(a_row[ai], t_row[ti], spec.tolerance_for(col)):
            out.append(f"{label}{col}: 答え {_show(a_row[ai])} / 正解 {_show(t_row[ti])}")
    return out


def _compare_keyed(spec, answer, truth, keys, compared) -> list[str]:
    def keyed(rows, side: int, who: str) -> dict:
        out: dict[tuple, tuple] = {}
        dups = []
        for r in rows:
            k = tuple(_key_text(r[col[side]]) for col in keys)
            if k in out:
                dups.append(k)
            out[k] = r
        if dups:
            msg = f"{who}のキーが重複している: {_fmt_keys(dups)}"
            if who == "正解":
                raise SpecError(msg)
            raise _Mismatch(msg)
        return out

    a_map = keyed(answer.rows, 1, "答え")
    t_map = keyed(truth.rows, 2, "正解")
    details = []
    missing = [k for k in t_map if k not in a_map]
    extra = [k for k in a_map if k not in t_map]
    if missing or extra:
        details.append(f"行数 答え {len(a_map)} / 正解 {len(t_map)}")
    if missing:
        details.append(f"答えにないキー {len(missing)} 件: {_fmt_keys(missing)}")
    if extra:
        details.append(f"正解にないキー {len(extra)} 件: {_fmt_keys(extra)}")
    for k, t_row in t_map.items():
        if k in a_map:
            details += _row_diffs(spec, a_map[k], t_row, compared, label=f"{_fmt_key(k)} ")
    return details


def _compare_bag(spec, a_rows, t_rows, compared, label: str) -> list[str]:
    """キーなしで、行の集まりとして比べる（順不同）。"""
    if len(a_rows) != len(t_rows):
        return [f"{label}行数 答え {len(a_rows)} / 正解 {len(t_rows)}"]
    if len(t_rows) == 1:
        return _row_diffs(spec, a_rows[0], t_rows[0], compared, label=label)
    remaining = list(a_rows)
    unmatched = 0
    for t_row in t_rows:
        for i, a_row in enumerate(remaining):
            if not _row_diffs(spec, a_row, t_row, compared, label=""):
                del remaining[i]
                break
        else:
            unmatched += 1
    if unmatched:
        cols = ", ".join(c for c, _, _ in compared)
        return [f"{label}正解の {unmatched} 行が答えに見つからない（比べた列: {cols}）"]
    return []


def _compare_ordered(spec, answer, truth, compared, a_idx, t_idx) -> list[str]:
    def sort_rows(rows, idx):
        rc = spec.rank_column
        if rc and rc in idx:
            i = idx[rc]
            return sorted(rows, key=lambda r: (r[i] is None, normalize(r[i]) if r[i] is not None else 0))
        return list(rows)

    a_rows = sort_rows(answer.rows, a_idx)
    t_rows = sort_rows(truth.rows, t_idx)
    # 順位の列そのものは並びで比べたので、値としては比べない（同順位の入れ替わりを許すため）
    compared = [c for c in compared if c[0] != spec.rank_column]
    if len(a_rows) != len(t_rows):
        return [f"行数 答え {len(a_rows)} / 正解 {len(t_rows)}"]

    # 正解の tie_column が同じ値の連続した行を1グループにし、グループ内は順不同で比べる
    groups: list[tuple[int, int]] = []
    start = 0
    for i in range(1, len(t_rows) + 1):
        if (
            i == len(t_rows)
            or not spec.tie_column
            or _key_text(t_rows[i][t_idx[spec.tie_column]]) != _key_text(t_rows[start][t_idx[spec.tie_column]])
        ):
            groups.append((start, i))
            start = i
    details = []
    for s, e in groups:
        label = f"{s + 1}位: " if e - s == 1 else f"{s + 1}〜{e}位: "
        details += _compare_bag(spec, a_rows[s:e], t_rows[s:e], compared, label=label)
    return details


def _fmt_key(k: tuple) -> str:
    return "(" + ", ".join("NULL" if v is None else v for v in k) + ")"


def _fmt_keys(keys: list[tuple]) -> str:
    shown = ", ".join(_fmt_key(k) for k in keys[:3])
    return shown + (" ..." if len(keys) > 3 else "")


# --- 結果のハッシュ -------------------------------------------------------------


def result_hash(table: ResultTable) -> str:
    """結果の中身のハッシュ（列名は小文字・列順と行順によらない）。同じ結果かどうかの目印。"""
    order = sorted(range(len(table.columns)), key=lambda i: table.columns[i].lower())
    cols = [table.columns[i].lower() for i in order]

    def cell(v):
        n = normalize(v)
        return _decimal_text(n) if isinstance(n, Decimal) else n

    rows = sorted(json.dumps([cell(r[i]) for i in order], ensure_ascii=False, default=str) for r in table.rows)
    payload = json.dumps({"columns": cols, "rows": rows}, ensure_ascii=False)
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()
