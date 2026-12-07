"""採点の CLI。

    uv run dbt-gcp-eval init  --project P
    uv run dbt-gcp-eval score --project P --config C0 --question K1 --answerer human --sql-file answers/human/C0/K1.sql
    uv run dbt-gcp-eval score-human --project P [--config C0 ...] [--question K1 ...]
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Callable, Sequence

from .scoring import ANSWERERS, Attempt, Scorer
from .spec import CONFIG_IDS, QUESTION_IDS, load_specs, DEFAULT_SPEC_PATH
from .warehouse import Warehouse

EVAL_DIR = Path(__file__).resolve().parents[2]
HUMAN_ANSWERS_DIR = EVAL_DIR / "answers" / "human"

WarehouseFactory = Callable[[argparse.Namespace], Warehouse]


def bigquery_factory(args: argparse.Namespace) -> Warehouse:
    from .warehouse import BigQueryWarehouse

    return BigQueryWarehouse(args.project, location=args.location, maximum_bytes_billed=args.max_bytes_billed)


def _add_common(p: argparse.ArgumentParser) -> None:
    p.add_argument("--project", default=os.environ.get("PROJECT_ID"), help="検証用プロジェクト（環境変数 PROJECT_ID でも可）")
    p.add_argument("--location", default="US", help="BigQuery のロケーション（既定 US）")
    p.add_argument(
        "--max-bytes-billed",
        type=int,
        default=10 * 1024**3,
        help="1ジョブの課金バイトの上限（既定 10 GiB）",
    )
    p.add_argument("--spec", default=str(DEFAULT_SPEC_PATH), help="照合の決めごと（YAML）")


def _add_score_flags(p: argparse.ArgumentParser) -> None:
    p.add_argument("--no-write", action="store_true", help="eval.attempts に書かない（採点だけ）")
    p.add_argument("--json", action="store_true", help="記録する行を JSON で出す")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="dbt-gcp-eval", description="回答 SQL を truth と照合して eval.attempts に記録する")
    sub = parser.add_subparsers(dest="command", required=True)

    p_init = sub.add_parser("init", help="eval.attempts を作る（なければ）")
    _add_common(p_init)

    p_score = sub.add_parser("score", help="1本の SQL を採点する")
    _add_common(p_score)
    _add_score_flags(p_score)
    p_score.add_argument("--config", required=True, choices=CONFIG_IDS)
    p_score.add_argument("--question", required=True, type=str.upper, choices=QUESTION_IDS)
    p_score.add_argument("--trial", type=int, default=1)
    p_score.add_argument("--answerer", required=True, choices=ANSWERERS)
    p_score.add_argument("--stage", default=None, choices=("a", "b", "n/a"), help="gemini は a / b を必ず指定。ほかは n/a（既定）")
    src = p_score.add_mutually_exclusive_group(required=True)
    src.add_argument("--sql-file", type=Path)
    src.add_argument("--sql", help="SQL の文字列")

    p_human = sub.add_parser("score-human", help=f"{HUMAN_ANSWERS_DIR.relative_to(EVAL_DIR)} の回答をまとめて採点する")
    _add_common(p_human)
    _add_score_flags(p_human)
    p_human.add_argument("--config", nargs="*", choices=CONFIG_IDS, default=None)
    p_human.add_argument("--question", nargs="*", type=str.upper, choices=QUESTION_IDS, default=None)
    p_human.add_argument("--trial", type=int, default=1)
    p_human.add_argument("--answers-dir", type=Path, default=HUMAN_ANSWERS_DIR)
    return parser


def human_answer_files(answers_dir: Path, configs=None, questions=None) -> list[tuple[str, str, Path]]:
    """answers/human/<構成>/<問い>.sql を (構成, 問い, パス) で返す。"""
    found = []
    for config in configs or CONFIG_IDS:
        for qid in questions or QUESTION_IDS:
            path = answers_dir / config / f"{qid}.sql"
            if path.is_file():
                found.append((config, qid, path))
    return found


def _display_path(path: Path) -> str:
    try:
        return str(path.resolve().relative_to(EVAL_DIR))
    except ValueError:
        return str(path)


def _report(row: dict, as_json: bool) -> None:
    if as_json:
        print(json.dumps(row, ensure_ascii=False))
        return
    mark = "OK" if row["correct"] else "NG"
    print(
        f"{mark} {row['attempt_key']}  {row['reason']}"
        f"  lines={row['line_count']} joins={row['join_count']} ctes={row['cte_count']}"
        f" bytes={row['bytes_processed']}"
    )


def main(argv: Sequence[str] | None = None, warehouse_factory: WarehouseFactory = bigquery_factory) -> int:
    args = build_parser().parse_args(argv)
    if not args.project:
        print("--project か環境変数 PROJECT_ID を指定してください", file=sys.stderr)
        return 2
    scorer = Scorer(warehouse_factory(args), specs=load_specs(args.spec))

    if args.command == "init":
        scorer.init_tables()
        print(f"{args.project}.eval.attempts を作りました（すでにあれば何もしない）")
        return 0

    if args.command == "score":
        stage = args.stage or "n/a"
        if args.sql_file:
            sql, source = args.sql_file.read_text(encoding="utf-8"), _display_path(args.sql_file)
        else:
            sql, source = args.sql, None
        try:
            attempt = Attempt(args.config, args.question, args.trial, stage, args.answerer, sql, source)
        except ValueError as e:
            print(str(e), file=sys.stderr)
            return 2
        targets = [attempt]
    else:
        files = human_answer_files(args.answers_dir, args.config, args.question)
        if not files:
            print(f"回答ファイルがない: {args.answers_dir}", file=sys.stderr)
            return 1
        targets = [
            Attempt(config, qid, args.trial, "n/a", "human", path.read_text(encoding="utf-8"), _display_path(path))
            for config, qid, path in files
        ]

    for attempt in targets:
        row = scorer.score(attempt) if args.no_write else scorer.record(attempt)
        _report(row, args.json)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
