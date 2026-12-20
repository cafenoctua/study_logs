"""採点の CLI。

    uv run dbt-gcp-eval init  --project P
    uv run dbt-gcp-eval score --project P --config C0 --question K1 --answerer human --sql-file answers/human/C0/K1.sql
    uv run dbt-gcp-eval score-human --project P [--config C0 ...] [--question K1 ...]
    uv run dbt-gcp-eval accuracy --project P
    uv run dbt-gcp-eval agents-sync --project P [--config C1 ...] [--stage kc_import]
    uv run dbt-gcp-eval gemini-run --project P --stage kc_off|kc_on|kc_import [--config C1 ...] [--question K1 ...] [--trials 1] [--redo]
    uv run dbt-gcp-eval gemini-run --project P --dry-run
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Callable, Sequence

from .contamination import DEFAULT_HARNESS_PATH, load_allowed
from .scoring import ANSWERERS, GEMINI_STAGES, Attempt, Scorer, summarize
from .spec import CONFIG_IDS, QUESTION_IDS, load_specs, DEFAULT_SPEC_PATH
from .warehouse import Warehouse

EVAL_DIR = Path(__file__).resolve().parents[2]
HUMAN_ANSWERS_DIR = EVAL_DIR / "answers" / "human"

WarehouseFactory = Callable[[argparse.Namespace], Warehouse]
ChatClientFactory = Callable[[argparse.Namespace, "HarnessConfig"], "ChatClient"]
AgentClientFactory = Callable[[argparse.Namespace, "HarnessConfig"], "AgentClient"]
KcCheckerFactory = Callable[[argparse.Namespace, "HarnessConfig"], "KcChecker"]


def bigquery_factory(args: argparse.Namespace) -> Warehouse:
    from .warehouse import BigQueryWarehouse

    return BigQueryWarehouse(
        args.project, location=args.location, maximum_bytes_billed=args.max_bytes_billed, credentials=_credentials(args)
    )


def gemini_factory(args: argparse.Namespace, harness) -> "ChatClient":
    from .gemini import GeminiChatClient

    return GeminiChatClient(location=harness.location, credentials=_credentials(args))


def agent_factory(args: argparse.Namespace, harness) -> "AgentClient":
    from .gemini import GeminiAgentClient

    return GeminiAgentClient(location=harness.location, credentials=_credentials(args))


def kc_checker_factory(args: argparse.Namespace, harness) -> "KcChecker":
    from .knowledge_catalog import DataplexKcChecker

    return DataplexKcChecker(args.project, harness.knowledge_catalog, credentials=_credentials(args))


def _credentials(args: argparse.Namespace):
    from .auth import credentials

    return credentials(getattr(args, "impersonate_service_account", None), args.project)


def _add_common(p: argparse.ArgumentParser) -> None:
    p.add_argument("--project", default=os.environ.get("PROJECT_ID"), help="検証用プロジェクト（環境変数 PROJECT_ID でも可）")
    p.add_argument("--location", default="US", help="BigQuery のロケーション（既定 US）")
    p.add_argument(
        "--impersonate-service-account",
        default=os.environ.get("IMPERSONATE_SERVICE_ACCOUNT"),
        help="ADC の人として impersonate する SA（例: sa-eval のメール。環境変数 IMPERSONATE_SERVICE_ACCOUNT でも可）。空なら ADC のまま",
    )
    p.add_argument(
        "--max-bytes-billed",
        type=int,
        default=10 * 1024**3,
        help="1ジョブの課金バイトの上限（既定 10 GiB）",
    )
    p.add_argument("--spec", default=str(DEFAULT_SPEC_PATH), help="照合の決めごと（YAML）")
    p.add_argument("--harness", type=Path, default=DEFAULT_HARNESS_PATH, help="試行の設定（YAML）。構成の公開層（混入の判定）もここから読む")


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
    p_score.add_argument(
        "--stage", default=None, choices=(*GEMINI_STAGES, "n/a"), help="gemini は kc_off / kc_on を必ず指定。ほかは n/a（既定）"
    )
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

    from .gemini import DEFAULT_OUT_DIR, DEFAULT_PROMPTS_PATH

    p_acc = sub.add_parser("accuracy", help="正答率（eval.accuracy。混入を除く）を出す")
    _add_common(p_acc)

    p_agents = sub.add_parser("agents-sync", help="構成ごとのデータエージェントを作る・直す（何度流してもよい）")
    _add_common(p_agents)
    p_agents.add_argument("--prompts", type=Path, default=DEFAULT_PROMPTS_PATH, help="問いの文（YAML）")
    p_agents.add_argument("--config", nargs="*", choices=CONFIG_IDS, default=None, help="絞る構成（既定は公開層のある全部）")
    p_agents.add_argument(
        "--stage", choices=GEMINI_STAGES, default=None,
        help="kc_import のときは、Knowledge Catalog の用語集を写した別のエージェント（ID の末尾 -kci）を揃える。ほかの段階は同じエージェント",
    )

    p_gem = sub.add_parser("gemini-run", help="データエージェントで Gemini に解かせて採点する")
    _add_common(p_gem)
    p_gem.add_argument("--prompts", type=Path, default=DEFAULT_PROMPTS_PATH, help="問いの文（YAML）")
    p_gem.add_argument("--config", nargs="*", choices=CONFIG_IDS, default=None, help="絞る構成（既定は公開層のある全部）")
    p_gem.add_argument("--question", nargs="*", type=str.upper, choices=QUESTION_IDS, default=None)
    p_gem.add_argument(
        "--stage", choices=GEMINI_STAGES, default=None,
        help="流す段階（dry run 以外は必須）。kc_off は Knowledge Catalog を作る前、kc_on は作ったあと、"
        "kc_import は作ったあと（用語集を写したエージェントで流す）",
    )
    p_gem.add_argument("--trials", type=int, default=None, help="試行の数（既定は harness の trials）")
    p_gem.add_argument(
        "--redo", action="store_true",
        help="eval.attempts にある試行も流し直す（問いの文を直したときなど）。集計は scored_at が最新の行を使う",
    )
    p_gem.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR, help="生の応答の保存先（git に入れない）")
    p_gem.add_argument(
        "--dry-run", action="store_true",
        help="エージェントの定義と chat のリクエストを組んで保存するだけ。API も BigQuery も Knowledge Catalog も呼ばない",
    )
    p_pe = sub.add_parser("phase-e", help="フェーズ E（機能別。specs/phase_e.yaml）のバリアントで Gemini に解かせて採点する")
    _add_common(p_pe)
    p_pe.add_argument("--experiment", required=True, help="specs/phase_e.yaml の experiments のキー（E1 など）")
    p_pe.add_argument("--variant", nargs="*", default=None, help="絞るバリアント")
    p_pe.add_argument("--question", nargs="*", type=str.upper, choices=QUESTION_IDS, default=None)
    p_pe.add_argument("--trials", type=int, default=None)
    p_pe.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)

    p_gl = sub.add_parser("phase-e-glossary", help="Knowledge Catalog の業務用語集を specs/glossary_terms.yaml に書き出す（フェーズ E の定義の文）")
    _add_common(p_gl)
    return parser


def _phase_e(args, warehouse_factory: WarehouseFactory) -> int:
    from .phase_e import load_phase_e, run
    from .scoring import summarize

    pe = load_phase_e()
    rows = run(pe, warehouse_factory(args), args.project, args.experiment, args.variant, args.question, args.trials,
               credentials=_credentials(args), out_dir=args.out_dir)
    print(_summary_line(summarize(rows)))
    return 0


def _phase_e_glossary(args) -> int:
    import yaml

    from .gemini import DEFAULT_PROMPTS_PATH, load_harness
    from .phase_e import DEFAULT_GLOSSARY_PATH

    harness = load_harness(args.harness, DEFAULT_PROMPTS_PATH)
    terms = kc_checker_factory(args, harness).glossary_terms()
    DEFAULT_GLOSSARY_PATH.write_text(
        "# Knowledge Catalog の業務用語集（dbt-gcp-business）を書き出したもの。フェーズ E の定義の文（どの置き場でも同じ文）\n"
        + yaml.safe_dump({"terms": terms}, allow_unicode=True, sort_keys=False), encoding="utf-8")
    print(f"{len(terms)} 件を {DEFAULT_GLOSSARY_PATH} に書きました")
    return 0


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
    mark = "MIX" if row.get("contaminated") else ("OK" if row["correct"] else "NG")
    mix = f"  混入: {', '.join(row['contamination_refs'])}" if row.get("contaminated") else ""
    print(
        f"{mark} {row['attempt_key']}  {row['reason']}{mix}"
        f"  lines={row['line_count']} joins={row['join_count']} ctes={row['cte_count']}"
        f" bytes={row['bytes_processed']}"
    )


def main(
    argv: Sequence[str] | None = None,
    warehouse_factory: WarehouseFactory = bigquery_factory,
    chat_client_factory: ChatClientFactory = gemini_factory,
    agent_client_factory: AgentClientFactory = agent_factory,
    kc_factory: KcCheckerFactory = kc_checker_factory,
) -> int:
    args = build_parser().parse_args(argv)
    if not args.project:
        print("--project か環境変数 PROJECT_ID を指定してください", file=sys.stderr)
        return 2
    if args.command == "agents-sync":
        return _agents_sync(args, agent_client_factory, kc_factory)
    if args.command == "gemini-run":
        return _gemini_run(args, warehouse_factory, chat_client_factory, agent_client_factory, kc_factory)
    if args.command == "accuracy":
        return _accuracy(args, warehouse_factory)
    if args.command == "phase-e":
        return _phase_e(args, warehouse_factory)
    if args.command == "phase-e-glossary":
        return _phase_e_glossary(args)
    scorer = _scorer(args, warehouse_factory)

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

    rows = []
    for attempt in targets:
        row = scorer.score(attempt) if args.no_write else scorer.record(attempt)
        rows.append(row)
        _report(row, args.json)
    if len(rows) > 1 and not args.json:
        print(_summary_line(summarize(rows)))
    return 0


def _scorer(args, warehouse_factory: WarehouseFactory, run_id: str | None = None) -> Scorer:
    return Scorer(
        warehouse_factory(args), specs=load_specs(args.spec), run_id=run_id,
        allowed=load_allowed(args.harness, project=args.project),
    )


def _summary_line(s: dict) -> str:
    acc = "—" if s["accuracy"] is None else f"{s['accuracy']:.1%}"
    return (
        f"正解 {s['correct']} / {s['scored']}（正答率 {acc}。混入 {s['contaminated']} 件は除外"
        f"、混入を判定できなかった {s['contamination_unknown']} 件は含む）"
    )


def _accuracy(args, warehouse_factory: WarehouseFactory) -> int:
    from .warehouse import QueryError

    wh = warehouse_factory(args)
    sql = (
        f"SELECT config, question_id, answerer, context_stage, attempts, contaminated, contamination_unknown, scored, correct, accuracy"
        f" FROM `{wh.project}.eval.accuracy` ORDER BY config, question_id, answerer, context_stage"
    )
    try:
        run = wh.run_query(sql)
    except QueryError as e:
        print(f"eval.accuracy を読めない（先に `dbt-gcp-eval init` を流す）: {e}", file=sys.stderr)
        return 1
    cols = [c.lower() for c in run.result.columns]
    print("構成  問い  回答者  段階    正解/採点  正答率  混入  判定不能")
    for r in run.result.rows:
        d = dict(zip(cols, r))
        acc = "—" if d["accuracy"] is None else f"{float(d['accuracy']):.1%}"
        print(
            f"{d['config']:4}  {d['question_id']:4}  {d['answerer']:6}  {d['context_stage']:6}"
            f"  {d['correct']:>4}/{d['scored']:<4}  {acc:>6}  {d['contaminated']:>4}  {d['contamination_unknown']:>6}"
        )
    return 0


def _agents_sync(args, agent_client_factory: AgentClientFactory, kc_factory: KcCheckerFactory) -> int:
    from .gemini import imports_glossary, load_harness, sync_agents

    harness = load_harness(args.harness, args.prompts)
    terms = None
    if imports_glossary(args.stage):
        terms = kc_factory(args, harness).glossary_terms()
        print(f"Knowledge Catalog の業務用語集から用語を {len(terms)} 件読みました")
    try:
        result = sync_agents(
            harness, agent_client_factory(args, harness), args.project, configs=args.config, stage=args.stage, glossary_terms=terms
        )
    except ValueError as e:
        print(str(e), file=sys.stderr)
        return 2
    synced = [c for c, r in result.items() if r != "skipped"]
    print(f"データエージェント {len(synced)} 件を揃えました（{', '.join(f'{c}: {r}' for c, r in result.items())}）")
    return 0 if synced else 1


def _gemini_dry_run(args, harness) -> int:
    """認証もネットワークも使わない。エージェントの定義と chat のリクエストを out/dry-run/ に書く。"""
    from .gemini import agent_to_dict, build_agent, build_request, request_to_dict

    out = args.out_dir / "dry-run"
    n = 0
    for config in args.config or list(harness.configs):
        try:
            agent = build_agent(harness, config, args.project)
        except ValueError as e:
            print(f"SKIP {config}: {e}", file=sys.stderr)
            continue
        path = out / "agents" / f"{config}.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(agent_to_dict(agent), ensure_ascii=False, indent=2), encoding="utf-8")
        for qid in args.question or harness.questions:
            req = build_request(harness, config, qid, args.project)
            path = out / config / f"{qid}.json"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(request_to_dict(req), ensure_ascii=False, indent=2), encoding="utf-8")
            n += 1
    print(f"{n} 件のリクエストを {out} に書きました（API は呼んでいない。kc_off / kc_on のリクエスト。kc_import はエージェントが -kci になるだけ）")
    return 0 if n else 1


def _gemini_run(
    args,
    warehouse_factory: WarehouseFactory,
    chat_client_factory: ChatClientFactory,
    agent_client_factory: AgentClientFactory,
    kc_factory: KcCheckerFactory,
) -> int:
    from .gemini import AgentMismatch, load_harness, run_stage
    from .knowledge_catalog import KcStateMismatch

    harness = load_harness(args.harness, args.prompts)
    if args.dry_run:
        return _gemini_dry_run(args, harness)
    if not args.stage:
        print("--stage kc_off / kc_on / kc_import を指定してください（段階ごとに Knowledge Catalog の状態が違うため、1回に1段階）", file=sys.stderr)
        return 2

    scorer = _scorer(args, warehouse_factory)
    try:
        summary = run_stage(
            harness, args.stage,
            chat_client_factory(args, harness), agent_client_factory(args, harness), kc_factory(args, harness),
            scorer, out_dir=args.out_dir, configs=args.config, questions=args.question, trials=args.trials, redo=args.redo,
        )
    except (KcStateMismatch, AgentMismatch, ValueError) as e:
        print(str(e), file=sys.stderr)
        return 2
    print(
        f"段階 {summary.stage}: 採点 {len(summary.scored)} 件、実施済みで飛ばした {len(summary.skipped)} 件、"
        f"API の失敗 {len(summary.api_errors)} 件。生の応答: {args.out_dir / scorer.run_id}"
    )
    print(_summary_line(summarize(summary.scored)))
    return 1 if summary.api_errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
