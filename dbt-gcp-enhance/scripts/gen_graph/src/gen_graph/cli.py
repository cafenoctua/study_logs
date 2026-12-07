"""gen-graph CLI.

    uv run gen-graph --manifest target/semantic_manifest.json --graph-name c1_graph \
        --out models/marts/graph [--include-semantic-models a,b,c] [--check]

Exit codes: 0 = ok, 1 = --check found a difference, 2 = input / generation error.
"""

from __future__ import annotations

import argparse
import difflib
import sys
from pathlib import Path

from gen_graph.graph import build_graph
from gen_graph.manifest import GenGraphError, load_manifest
from gen_graph.render import render_report, render_sql


def _parse_args(argv: list[str] | None) -> argparse.Namespace:
    p = argparse.ArgumentParser(
        prog="gen-graph",
        description="MetricFlow の semantic_manifest.json から BigQuery Property Graph（Measures 付き）の dbt モデルを生成する",
    )
    p.add_argument("--manifest", required=True, help="semantic_manifest.json のパス")
    p.add_argument("--graph-name", required=True, help="グラフ名。<out>/<graph-name>.sql に書く")
    p.add_argument("--out", required=True, help="出力ディレクトリ（例: models/marts/graph）")
    p.add_argument(
        "--include-semantic-models",
        default=None,
        help="グラフに入れる semantic model をカンマ区切りで指定（省略時は全部）",
    )
    p.add_argument("--check", action="store_true", help="書き込まず、ディスク上のファイルと違えば終了コード 1")
    return p.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    include = [s.strip() for s in args.include_semantic_models.split(",") if s.strip()] if args.include_semantic_models else None
    try:
        manifest = load_manifest(args.manifest)
        graph = build_graph(manifest, args.graph_name, include)
    except GenGraphError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2

    sql = render_sql(graph)
    print(render_report(graph.report), end="")
    target = Path(args.out) / f"{args.graph_name}.sql"

    if args.check:
        current = target.read_text(encoding="utf-8") if target.exists() else None
        if current == sql:
            print(f"\ncheck: {target} は最新")
            return 0
        if current is None:
            print(f"\ncheck: {target} がない。gen-graph を実行して生成する", file=sys.stderr)
        else:
            diff = difflib.unified_diff(
                current.splitlines(keepends=True),
                sql.splitlines(keepends=True),
                fromfile=f"{target} (disk)",
                tofile=f"{target} (generated)",
            )
            print(f"\ncheck: {target} が manifest と一致しない。gen-graph を実行して更新する", file=sys.stderr)
            sys.stderr.writelines(diff)
        return 1

    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(sql, encoding="utf-8")
    print(f"\nwrote: {target}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
