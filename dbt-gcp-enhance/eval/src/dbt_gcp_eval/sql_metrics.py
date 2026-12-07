"""SQL の複雑さ（JOIN 数・行数・CTE 数）を sqlglot（BigQuery 方言）で数える。"""

from __future__ import annotations

from dataclasses import dataclass

import sqlglot
from sqlglot import exp


@dataclass(frozen=True)
class SqlMetrics:
    line_count: int
    join_count: int | None
    cte_count: int | None
    parse_error: str | None = None


def count_lines(sql: str) -> int:
    """空行とコメントだけの行を除いた行数。"""
    n = 0
    in_block = False
    for raw in sql.splitlines():
        line = raw.strip()
        if in_block:
            if "*/" in line:
                in_block = False
                line = line.split("*/", 1)[1].strip()
            else:
                continue
        if line.startswith("/*"):
            rest = line[2:]
            if "*/" in rest:
                line = rest.split("*/", 1)[1].strip()
            else:
                in_block = True
                continue
        if not line or line.startswith("--") or line.startswith("#"):
            continue
        n += 1
    return n


def measure(sql: str) -> SqlMetrics:
    """JOIN 数はサブクエリ・CTE の中も含めた JOIN 句の数（カンマ結合・UNNEST の結合も1つと数える）。

    sqlglot が読めない SQL（GQL の GRAPH_TABLE など）は join_count / cte_count を None にし、
    parse_error に理由を残す。行数はいつでも数える。
    """
    lines = count_lines(sql)
    try:
        trees = [t for t in sqlglot.parse(sql, read="bigquery") if t is not None]
    except sqlglot.errors.SqlglotError as e:
        return SqlMetrics(lines, None, None, f"{type(e).__name__}: {str(e).splitlines()[0][:200]}")
    if not trees:
        return SqlMetrics(lines, None, None, "SQL が空")
    joins = sum(len(list(t.find_all(exp.Join))) for t in trees)
    ctes = sum(len(list(t.find_all(exp.CTE))) for t in trees)
    return SqlMetrics(lines, joins, ctes)
