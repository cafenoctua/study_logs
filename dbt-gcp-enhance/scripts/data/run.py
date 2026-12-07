#!/usr/bin/env python3
"""scripts/data の SQL を順に bq query で実行する。

- SQL の中の ${PROJECT_ID} を --project の値に置き換える
- 1ファイルを「行末の ;」で文に分け、文ごとに bq query を1回呼ぶ
- --dry-run: bq に --dry_run を渡す（データセット・テーブルが既にある前提）
- --check:   生成テーブルへの参照を、そのテーブルを作る SELECT の CTE に展開してから dry run する。
             データセットがまだなくても、公開データだけで SQL の正しさを確かめられる

使い方は README.md を参照。標準ライブラリだけで動く（python3 run.py / uv run run.py）。
"""

from __future__ import annotations

import argparse
import glob
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent

# 引数なしで実行するファイル。00（プロファイリング）・90（フェーズ B の投入）・naive_check は明示して実行する
DEFAULT_GLOB = "[1-8][0-9]_*.sql"

REF_RE = re.compile(r"`\$\{PROJECT_ID\}\.(\w+)\.(\w+)`")
CREATE_RE = re.compile(
    r"^\s*CREATE\s+OR\s+REPLACE\s+TABLE\s+`\$\{PROJECT_ID\}\.(\w+)\.(\w+)`\s+AS\s+(.*)$",
    re.IGNORECASE | re.DOTALL,
)
# 行末の ; で文を区切る（文字列リテラルの中で行末に ; を置かない約束）
STMT_END_RE = re.compile(r";[ \t]*(?:--[^\n]*)?$", re.MULTILINE)


@dataclass
class Statement:
    path: Path
    index: int  # ファイル内の何番目の文か（1始まり）
    sql: str
    target: str | None = None  # CREATE TABLE の作成先（dataset.table）
    body: str | None = None  # CREATE TABLE ... AS の後ろの SELECT
    refs: list[str] = field(default_factory=list)

    @property
    def label(self) -> str:
        what = f"-> {self.target}" if self.target else "(query)"
        return f"{self.path.name}#{self.index} {what}"


def strip_leading_comments(sql: str) -> str:
    lines = sql.strip().splitlines()
    while lines and (not lines[0].strip() or lines[0].strip().startswith("--")):
        lines.pop(0)
    return "\n".join(lines).strip()


def parse_file(path: Path) -> list[Statement]:
    text = path.read_text(encoding="utf-8")
    stmts: list[Statement] = []
    pos = 0
    chunks: list[str] = []
    for m in STMT_END_RE.finditer(text):
        chunks.append(text[pos : m.start()])
        pos = m.end()
    chunks.append(text[pos:])
    for chunk in chunks:
        sql = strip_leading_comments(chunk)
        if not sql:
            continue
        st = Statement(path=path, index=len(stmts) + 1, sql=sql)
        m = CREATE_RE.match(sql)
        if m:
            st.target = f"{m.group(1)}.{m.group(2)}"
            st.body = m.group(3).strip()
        source = st.body if st.body is not None else sql
        st.refs = sorted({f"{a}.{b}" for a, b in REF_RE.findall(source)})
        stmts.append(st)
    return stmts


def build_catalog() -> tuple[dict[str, Statement], dict[str, int]]:
    """全 SQL ファイルから「どのテーブルをどの文が作るか」を集める。"""
    catalog: dict[str, Statement] = {}
    order: dict[str, int] = {}
    for i, path in enumerate(sorted(HERE.glob("*.sql"))):
        for st in parse_file(path):
            if st.target:
                catalog[st.target] = st
                order[st.target] = i * 1000 + st.index
    return catalog, order


def cte_name(table: str) -> str:
    return table.replace(".", "__")


def inline_query(st: Statement, catalog: dict[str, Statement], order: dict[str, int]) -> str:
    """生成テーブルへの参照を CTE に展開した SELECT を返す（--check 用）。"""
    needed: set[str] = set()
    stack = list(st.refs)
    while stack:
        t = stack.pop()
        if t in needed:
            continue
        if t not in catalog:
            raise SystemExit(f"[check] {st.label}: {t} を作る SQL が見つからない")
        needed.add(t)
        stack.extend(catalog[t].refs)

    def replace_refs(sql: str) -> str:
        return REF_RE.sub(lambda m: cte_name(f"{m.group(1)}.{m.group(2)}"), sql)

    body = st.body if st.body is not None else st.sql
    if not needed:
        return body
    ctes = [
        f"{cte_name(t)} AS (\n{replace_refs(catalog[t].body or '')}\n)"
        for t in sorted(needed, key=lambda t: order[t])
    ]
    return "WITH\n" + ",\n".join(ctes) + f"\nSELECT * FROM (\n{replace_refs(body)}\n)"


def bq(sql: str, billing_project: str, location: str, dry_run: bool, max_rows: int) -> int:
    cmd = [
        "bq",
        f"--project_id={billing_project}",
        f"--location={location}",
        "query",
        "--use_legacy_sql=false",
        "--format=pretty",
        f"--max_rows={max_rows}",
    ]
    if dry_run:
        cmd.append("--dry_run")
    cmd.append(sql)
    return subprocess.run(cmd).returncode


def resolve_files(patterns: list[str]) -> list[Path]:
    if not patterns:
        patterns = [DEFAULT_GLOB]
    files: list[Path] = []
    for p in patterns:
        matched = sorted(glob.glob(str(HERE / p))) or sorted(glob.glob(p))
        if not matched:
            raise SystemExit(f"ファイルが見つからない: {p}")
        for f in matched:
            path = Path(f).resolve()
            if path not in files:
                files.append(path)
    return files


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="*", help=f"実行する SQL（glob 可）。省略時は {DEFAULT_GLOB}")
    ap.add_argument("--project", default=os.environ.get("PROJECT_ID"), help="${PROJECT_ID} に入れる値（環境変数 PROJECT_ID でも可）")
    ap.add_argument("--billing-project", help="bq のジョブを実行するプロジェクト（省略時は --project）")
    ap.add_argument("--location", default="US")
    ap.add_argument("--max-rows", type=int, default=10000, help="結果を表示する最大行数")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="bq に --dry_run を渡す（何も作らない）")
    mode.add_argument("--check", action="store_true", help="生成テーブルを CTE に展開して dry run する（何も作らない）")
    ap.add_argument("--print-sql", action="store_true", help="bq に渡す SQL を表示する")
    args = ap.parse_args()

    if not args.project and not args.check:
        ap.error("--project か環境変数 PROJECT_ID が必要")
    project = args.project or "check-only"
    billing = args.billing_project or project
    if args.check and billing == "check-only":
        ap.error("--check には --billing-project（dry run を投げるプロジェクト）が必要")

    catalog, order = build_catalog()
    failed = 0
    for path in resolve_files(args.files):
        for st in parse_file(path):
            sql = inline_query(st, catalog, order) if args.check else st.sql
            sql = sql.replace("${PROJECT_ID}", project)
            print(f"=== {st.label}", flush=True)
            if args.print_sql:
                print(sql, flush=True)
            rc = bq(sql, billing, args.location, args.dry_run or args.check, args.max_rows)
            if rc != 0:
                failed += 1
                print(f"!!! 失敗: {st.label}", file=sys.stderr, flush=True)
                if not (args.dry_run or args.check):
                    return rc
    if failed:
        print(f"{failed} 文が失敗した", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
