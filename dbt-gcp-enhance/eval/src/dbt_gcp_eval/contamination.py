"""回答 SQL が構成の公開層の外を使っていないか（混入）を調べる。

構成ごとに使ってよいもの = harness.yaml の configs.<構成> の tables / property_graphs（と measures）。
それ以外を参照していたら「混入」として、誤答とは別に記録する（集計の正答率からは外す）。

例: C0 での GRAPH_TABLE / GRAPH_EXPAND / MEASURE( / AGG(、stg_ のテーブル、raw_vault、
src / truth / eval のデータセット、ほかの構成のデータセット。

- 参照しているテーブルは sqlglot（BigQuery 方言）で取る。sqlglot が読めない SQL（GQL の GRAPH_TABLE など）は
  正規表現で取る（バッククォートの名前、FROM / JOIN のあとのドット区切りの名前）
- GRAPH_TABLE(<graph>) / GRAPH_EXPAND(<graph>) の Graph と、Graph・Measures の構文はいつも正規表現で見る
- 公開層が未設定（tables も property_graphs も空）の構成は判定できないので None
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

import sqlglot
import yaml
from sqlglot import exp

DEFAULT_HARNESS_PATH = Path(__file__).resolve().parents[2] / "harness.yaml"

# Graph の構文（property_graphs がない構成では使えない）
GRAPH_FEATURES = {"GRAPH_TABLE": re.compile(r"\bGRAPH_TABLE\s*\(", re.I), "GRAPH_EXPAND": re.compile(r"\bGRAPH_EXPAND\s*\(", re.I)}
# Measures の構文（measures: true でない構成では使えない）。ARRAY_AGG などは \b で除く
MEASURE_FEATURES = {"MEASURE": re.compile(r"\bMEASURE\s*\(", re.I), "AGG": re.compile(r"\bAGG\s*\(", re.I)}

_IDENT = r"[A-Za-z_][\w-]*"
_QUOTED_PATH = r"`[^`]+`(?:\s*\.\s*(?:`[^`]+`|[A-Za-z_]\w*))*"
_PLAIN_PATH = rf"{_IDENT}(?:\.{_IDENT})+"
_FROM_JOIN = re.compile(rf"\b(?:FROM|JOIN)\s+({_QUOTED_PATH}|{_PLAIN_PATH})(?:\s+(?:AS\s+)?([A-Za-z_]\w*))?", re.I)
_QUOTED_ANY = re.compile(_QUOTED_PATH)
_GRAPH_REF = re.compile(
    rf"\b(?:GRAPH_TABLE|GRAPH_EXPAND)\s*\(\s*(?:'([^']+)'|\"([^\"]+)\"|({_QUOTED_PATH}|{_PLAIN_PATH}|{_IDENT}))", re.I
)
_CTE_NAME = re.compile(r"(?:\bWITH(?:\s+RECURSIVE)?|,)\s*`?([A-Za-z_]\w*)`?\s+AS\s*\(", re.I)
_KEYWORDS = {"select", "where", "on", "using", "left", "right", "inner", "outer", "full", "cross", "join", "group", "order", "limit", "unnest", "window", "qualify", "having", "union"}


@dataclass(frozen=True)
class AllowedSet:
    """構成ごとに使ってよいもの。名前は小文字の `project.dataset.name`。"""

    tables: frozenset[str] = frozenset()
    property_graphs: frozenset[str] = frozenset()
    measures: bool = False

    @property
    def defined(self) -> bool:
        return bool(self.tables or self.property_graphs)


@dataclass(frozen=True)
class Contamination:
    contaminated: bool | None  # None = 公開層が未設定で判定できない
    refs: tuple[str, ...] = ()  # 公開層の外の参照（table:… / graph:… / feature:…）


def _qualify(name: str, project: str) -> str:
    parts = [p for p in name.lower().split(".") if p]
    if len(parts) == 2:
        parts = [project.lower(), *parts]
    return ".".join(parts)


def load_allowed(path: Path | str = DEFAULT_HARNESS_PATH, project: str = "") -> dict[str, AllowedSet]:
    """harness.yaml の configs から構成 → AllowedSet を作る（テーブルのプロジェクトを省いたものは project を補う）。"""
    data = yaml.safe_load(Path(path).read_text(encoding="utf-8")) or {}
    allowed = {}
    for cid, c in (data.get("configs") or {}).items():
        c = c or {}
        allowed[str(cid).upper()] = AllowedSet(
            tables=frozenset(_qualify(t, project) for t in c.get("tables") or ()),
            property_graphs=frozenset(_qualify(g, project) for g in c.get("property_graphs") or ()),
            measures=bool(c.get("measures", False)),
        )
    return allowed


def strip_comments(sql: str, strip_strings: bool = True) -> str:
    """コメントを消す（strip_strings なら文字列リテラルも '' にする）。バッククォートの名前は残す。"""
    out, i, n = [], 0, len(sql)
    while i < n:
        c = sql[i]
        two = sql[i : i + 2]
        if two == "--" or c == "#":
            j = sql.find("\n", i)
            i = n if j < 0 else j
            continue
        if two == "/*":
            j = sql.find("*/", i + 2)
            i = n if j < 0 else j + 2
            out.append(" ")
            continue
        if c == "`":
            j = sql.find("`", i + 1)
            j = n - 1 if j < 0 else j
            out.append(sql[i : j + 1])
            i = j + 1
            continue
        if c in "'\"":
            quote = sql[i : i + 3] if sql[i : i + 3] in ("'''", '"""') else c
            j = i + len(quote)
            while j < n and sql[j : j + len(quote)] != quote:
                j += 2 if sql[j] == "\\" else 1
            end = min(j + len(quote), n)
            out.append("''" if strip_strings else sql[i:end])
            i = end
            continue
        out.append(c)
        i += 1
    return "".join(out)


def _unquote(path: str) -> str:
    return re.sub(r"\s*\.\s*", ".", path.replace("`", "")).strip()


def _sqlglot_refs(sql: str) -> tuple[set[str], set[str]] | None:
    """sqlglot で (参照しているテーブル, 別名と CTE の名前) を取る。読めなければ None。"""
    try:
        trees = [t for t in sqlglot.parse(sql, read="bigquery") if t is not None]
    except sqlglot.errors.SqlglotError:
        return None
    refs, local = set(), set()
    for tree in trees:
        local |= {c.alias.lower() for c in tree.find_all(exp.CTE) if c.alias}
        for t in tree.find_all(exp.Table):
            if t.alias:
                local.add(t.alias.lower())
            name = ".".join(p.name for p in t.parts if p.name)
            if name:
                refs.add(name)
    return refs, local


def _regex_refs(sql: str) -> tuple[set[str], set[str]]:
    """正規表現で (参照しているテーブル, 別名と CTE の名前) を取る。"""
    refs, local = set(), {m.group(1).lower() for m in _CTE_NAME.finditer(sql)}
    for m in _FROM_JOIN.finditer(sql):
        refs.add(_unquote(m.group(1)))
        if m.group(2) and m.group(2).lower() not in _KEYWORDS:
            local.add(m.group(2).lower())
    for m in _QUOTED_ANY.finditer(sql):  # FROM / JOIN 以外の場所のバッククォートの名前（ドットを含むもの）
        path = _unquote(m.group(0))
        if "." in path:
            refs.add(path)
    return refs, local


def referenced_objects(sql: str, project: str) -> tuple[set[str], set[str], set[str]]:
    """(テーブル, Graph, 使った構文) を返す。名前は小文字の `project.dataset.name`（1語の名前は CTE とみなして除く）。"""
    clean = strip_comments(sql)
    graphs = set()
    for m in _GRAPH_REF.finditer(strip_comments(sql, strip_strings=False)):
        graphs.add(_qualify(_unquote(next(g for g in m.groups() if g)), project))
    # GRAPH_TABLE( … ) の中身は GQL なので、テーブルの抽出からは外す
    clean_for_tables = re.sub(r"\bGRAPH_(?:TABLE|EXPAND)\s*\(\s*(?:" + _QUOTED_PATH + r"|" + _PLAIN_PATH + r"|" + _IDENT + r"|'')", "GRAPH_REF(", clean, flags=re.I)

    parsed = _sqlglot_refs(clean_for_tables) if not graphs else None
    refs, local = parsed if parsed is not None else _regex_refs(clean_for_tables)
    tables = set()
    for r in refs:
        parts = r.lower().split(".")
        if len(parts) < 2:
            continue  # CTE か、データセットのない名前（BigQuery では流れない）
        if len(parts) == 2 and parts[0] in local:
            continue  # 別名.配列（暗黙の UNNEST）
        tables.add(_qualify(r, project))
    tables -= graphs
    features = {name for name, rx in {**GRAPH_FEATURES, **MEASURE_FEATURES}.items() if rx.search(clean)}
    return tables, graphs, features


def check(sql: str, allowed: AllowedSet | None, project: str) -> Contamination:
    """SQL が公開層の外を参照していれば contaminated=True と、その参照を返す。"""
    if allowed is None or not allowed.defined:
        return Contamination(None)
    if not (sql or "").strip():
        return Contamination(False)
    tables, graphs, features = referenced_objects(sql, project)
    refs = [f"table:{t}" for t in sorted(tables) if t not in allowed.tables and t not in allowed.property_graphs]
    refs += [f"graph:{g}" for g in sorted(graphs) if g not in allowed.property_graphs]
    if not allowed.property_graphs:
        refs += [f"feature:{f}" for f in sorted(features & set(GRAPH_FEATURES))]
    if not allowed.measures:
        refs += [f"feature:{f}" for f in sorted(features & set(MEASURE_FEATURES))]
    return Contamination(bool(refs), tuple(refs))
