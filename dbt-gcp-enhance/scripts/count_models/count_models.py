#!/usr/bin/env python3
"""構成（C0〜C4）ごとに、作る量（モデル数・行数・semantic model・指標・Graph）を数える。

どのファイルがどの構成のものかは count_models.toml に書く（フォルダの決まりで対応させる）。
semantic model と指標は dbt/target/semantic_manifest.json から数えるので、先に `dbt parse` しておく。
標準ライブラリだけで動く（Python 3.11 以上）。

    python3 scripts/count_models/count_models.py            # Markdown の表
    python3 scripts/count_models/count_models.py --json     # JSON

数え方
- 行数は、空行とコメントだけの行（SQL の `--`・Jinja の `{# #}`、YAML の `#`）を除いた行
- semantic model まわりの YAML の行: 次のキーで始まるブロック（そのキーの行と、それより深いインデントの行）
  semantic_model / agg_time_dimension / derived_semantics / time_spine / entity / dimension / granularity / metrics
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEFAULT_CONFIG = HERE / "count_models.toml"
DEFAULT_DBT_DIR = HERE.parent.parent / "dbt"

SEMANTIC_KEYS = {
    "semantic_model", "agg_time_dimension", "derived_semantics", "time_spine",
    "entity", "dimension", "granularity", "metrics",
}
YAML_KEY_RE = re.compile(r"^(?:- )?([A-Za-z_][A-Za-z0-9_]*):")
PROPERTY_GRAPH_RE = re.compile(r"materialized\s*=\s*['\"]property_graph['\"]")


# --- line counting ---------------------------------------------------------------------------------


def sql_lines(text: str) -> int:
    n = 0
    in_jinja_comment = False
    for raw in text.splitlines():
        line = raw.strip()
        if in_jinja_comment:
            if "#}" in line:
                in_jinja_comment = False
                line = line.split("#}", 1)[1].strip()
            else:
                continue
        if line.startswith("{#"):
            if "#}" not in line:
                in_jinja_comment = True
                continue
            line = line.split("#}", 1)[1].strip()
        if not line or line.startswith("--"):
            continue
        n += 1
    return n


def yaml_lines(text: str) -> tuple[int, int]:
    """(行数, うち semantic model まわりの行数)"""
    total = semantic = 0
    block_indent: int | None = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        total += 1
        if block_indent is not None and indent > block_indent:
            semantic += 1
            continue
        block_indent = None
        m = YAML_KEY_RE.match(line)
        if m and m.group(1) in SEMANTIC_KEYS:
            semantic += 1
            block_indent = indent
    return total, semantic


# --- configuration -------------------------------------------------------------------------------


@dataclass
class Files:
    models: set[Path] = field(default_factory=set)
    graphs: set[Path] = field(default_factory=set)
    snapshots: set[Path] = field(default_factory=set)
    yaml: dict[Path, str] = field(default_factory=dict)  # path -> yaml_semantic mode
    analyses: set[Path] = field(default_factory=set)

    def merge(self, other: "Files") -> "Files":
        out = Files(
            models=self.models | other.models,
            graphs=self.graphs | other.graphs,
            snapshots=self.snapshots | other.snapshots,
            yaml=dict(other.yaml),
            analyses=set(self.analyses),
        )
        out.yaml.update(self.yaml)  # 自分の指定を優先する
        return out


def expand(dbt_dir: Path, patterns: list[str], exclude: set[Path]) -> set[Path]:
    out: set[Path] = set()
    for pat in patterns:
        for p in dbt_dir.glob(pat):
            if p.is_file() and p.resolve() not in exclude:
                out.add(p.resolve())
    return out


def collect(dbt_dir: Path, spec: dict) -> Files:
    exclude = set()
    for pat in spec.get("exclude", []):
        exclude |= {p.resolve() for p in dbt_dir.glob(pat) if p.is_file()}
    files = Files()
    for p in expand(dbt_dir, spec.get("models", []), exclude):
        if PROPERTY_GRAPH_RE.search(p.read_text(encoding="utf-8")):
            files.graphs.add(p)
        else:
            files.models.add(p)
    files.snapshots = expand(dbt_dir, spec.get("snapshots", []), exclude)
    mode = spec.get("yaml_semantic", "include")
    if mode not in ("include", "exclude"):
        raise SystemExit(f"{spec.get('name')}: yaml_semantic は include か exclude: {mode}")
    files.yaml = {p: mode for p in expand(dbt_dir, spec.get("yaml", []), exclude)}
    files.analyses = expand(dbt_dir, spec.get("analyses", []), exclude)
    return files


# --- semantic manifest ---------------------------------------------------------------------------


def load_semantic(path: Path) -> tuple[dict[str, str], dict[str, dict]]:
    """(semantic model 名 -> データセット, 指標名 -> 指標)"""
    if not path.exists():
        raise SystemExit(f"{path} がない。dbt/ で先に `dbt parse` する")
    m = json.loads(path.read_text(encoding="utf-8"))
    sms = {sm["name"]: (sm.get("node_relation") or {}).get("schema_name", "") for sm in m["semantic_models"]}
    measure_owner = {
        meas["name"]: sm["name"] for sm in m["semantic_models"] for meas in sm.get("measures") or []
    }
    metrics = {x["name"]: x for x in m["metrics"]}
    for x in metrics.values():
        x["_measure_owner"] = measure_owner
    return sms, metrics


def metric_models(name: str, metrics: dict[str, dict], seen: set[str] | None = None) -> set[str]:
    """指標が（入力の指標を含めて）参照する semantic model"""
    seen = seen or set()
    if name in seen or name not in metrics:
        return set()
    seen.add(name)
    x = metrics[name]
    tp = x.get("type_params") or {}
    out: set[str] = set()
    agg = tp.get("metric_aggregation_params") or {}
    if agg.get("semantic_model"):
        out.add(agg["semantic_model"])
    owner = x["_measure_owner"]
    for meas in [tp.get("measure")] + list(tp.get("input_measures") or []):
        if meas and meas.get("name") in owner:
            out.add(owner[meas["name"]])
    inputs = [tp.get("numerator"), tp.get("denominator")] + list(tp.get("metrics") or [])
    conv = tp.get("conversion_type_params") or {}
    inputs += [conv.get("base_measure"), conv.get("conversion_measure")]
    for inp in inputs:
        if inp and inp.get("name"):
            if inp["name"] in owner:
                out.add(owner[inp["name"]])
            out |= metric_models(inp["name"], metrics, seen)
    return out


# --- counting ------------------------------------------------------------------------------------


def count(files: Files, datasets: set[str], sms: dict[str, str], metrics: dict[str, dict]) -> dict:
    yaml_total = yaml_sem = 0
    for p, mode in files.yaml.items():
        t, s = yaml_lines(p.read_text(encoding="utf-8"))
        yaml_total += t - s if mode == "exclude" else t
        yaml_sem += 0 if mode == "exclude" else s
    for p in files.snapshots:
        t, _ = yaml_lines(p.read_text(encoding="utf-8"))
        yaml_total += t
    own_sms = {n for n, ds in sms.items() if ds in datasets}
    simple = ratio_etc = 0
    for name, x in metrics.items():
        used = metric_models(name, metrics)
        if used and used <= own_sms:
            if x.get("type") == "simple":
                simple += 1
            else:
                ratio_etc += 1
    return {
        "models": len(files.models) + len(files.snapshots),
        "sql_lines": sum(sql_lines(p.read_text(encoding="utf-8")) for p in files.models),
        "yaml_lines": yaml_total,
        "yaml_semantic_lines": yaml_sem,
        "semantic_models": len(own_sms),
        "metrics_simple": simple,
        "metrics_other": ratio_etc,
        "graphs": len(files.graphs),
        "graph_lines": sum(sql_lines(p.read_text(encoding="utf-8")) for p in files.graphs),
        "analyses": len(files.analyses),
        "analysis_lines": sum(sql_lines(p.read_text(encoding="utf-8")) for p in files.analyses),
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    ap.add_argument("--dbt-dir", type=Path, default=DEFAULT_DBT_DIR)
    ap.add_argument("--json", action="store_true", help="JSON で出す")
    args = ap.parse_args(argv)

    cfg = tomllib.loads(args.config.read_text(encoding="utf-8"))
    dbt_dir = args.dbt_dir.resolve()
    sms, metrics = load_semantic(dbt_dir / cfg.get("semantic_manifest", "target/semantic_manifest.json"))

    specs = {c["name"]: c for c in cfg.get("configurations", [])}
    own_files = {name: collect(dbt_dir, spec) for name, spec in specs.items()}

    rows = []
    shared = cfg.get("shared")
    if shared:
        rows.append({"name": shared["name"], "description": shared.get("description", ""), "depends_on": [],
                     "own": count(collect(dbt_dir, shared), set(), sms, metrics), "total": None})
    for name, spec in specs.items():
        datasets = set(spec.get("semantic_datasets", []))
        own = count(own_files[name], datasets, sms, metrics)
        total = None
        deps = spec.get("depends_on", [])
        if deps:
            files = own_files[name]
            for d in deps:
                if d not in own_files:
                    raise SystemExit(f"{name}: depends_on の構成がない: {d}")
                files = files.merge(own_files[d])
                datasets |= set(specs[d].get("semantic_datasets", []))
            total = count(files, datasets, sms, metrics)
        rows.append({"name": name, "description": spec.get("description", ""), "depends_on": deps,
                     "own": own, "total": total})

    if args.json:
        json.dump(rows, sys.stdout, ensure_ascii=False, indent=2)
        print()
        return 0

    print("| 構成 | モデル | SQL 行 | YAML 行（うち semantic） | semantic model | 指標（simple / ratio など） | Graph（ファイル / 行） | 問いの SQL（ファイル / 行） |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")

    def line(label: str, c: dict, analyses: bool = True) -> str:
        a = f"{c['analyses']} / {c['analysis_lines']}" if analyses else "—"
        return (f"| {label} | {c['models']} | {c['sql_lines']} | {c['yaml_lines']}（{c['yaml_semantic_lines']}） | "
                f"{c['semantic_models']} | {c['metrics_simple']} / {c['metrics_other']} | "
                f"{c['graphs']} / {c['graph_lines']} | {a} |")

    for r in rows:
        print(line(r["name"], r["own"]))
        if r["total"]:
            print(line(f"{r['name']}（{' + '.join(r['depends_on'])} を含む）", r["total"], analyses=False))
    print()
    for r in rows:
        print(f"- {r['name']}: {r['description']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
