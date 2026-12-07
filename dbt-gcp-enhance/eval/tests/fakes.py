"""テスト用の偽の BigQuery。SQL の部分文字列 → 結果（または QueryError）を返す。"""

from __future__ import annotations

from typing import Any, Sequence

from dbt_gcp_eval.compare import ResultTable
from dbt_gcp_eval.warehouse import QueryError, QueryRun


class FakeWarehouse:
    def __init__(self, project: str = "test-proj") -> None:
        self.project = project
        self.responses: list[tuple[str, Any]] = []
        self.queries: list[str] = []
        self.inserted: dict[str, list[dict[str, Any]]] = {}

    def on(self, fragment: str, columns: Sequence[str] = (), rows: Sequence[Sequence[Any]] = (), **stats) -> "FakeWarehouse":
        self.responses.append((fragment, QueryRun(ResultTable.of(columns, rows), **stats)))
        return self

    def fail(self, fragment: str, message: str) -> "FakeWarehouse":
        self.responses.append((fragment, QueryError(message)))
        return self

    def serve_attempts(self) -> "FakeWarehouse":
        """eval.attempts の attempt_key を、これまでに書いた行から返す（本物と同じく書いた行が読める）。"""
        self.responses.append(("eval.attempts", self._attempt_keys))
        return self

    def _attempt_keys(self) -> QueryRun:
        keys = sorted({r["attempt_key"] for r in self.inserted.get("eval.attempts", [])})
        return QueryRun(ResultTable.of(["attempt_key"], [(k,) for k in keys]))

    def run_query(self, sql: str) -> QueryRun:
        self.queries.append(sql)
        for fragment, resp in self.responses:
            if fragment in sql:
                if isinstance(resp, Exception):
                    raise resp
                return resp() if callable(resp) else resp
        raise QueryError(f"fake: 想定していない SQL: {sql[:80]}")

    def insert_rows(self, table: str, rows: Sequence[dict[str, Any]]) -> None:
        self.inserted.setdefault(table, []).extend(dict(r) for r in rows)
