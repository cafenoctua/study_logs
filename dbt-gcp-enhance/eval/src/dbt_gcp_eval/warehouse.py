"""BigQuery とのやりとりを1つの interface にまとめる。テストでは偽物（FakeWarehouse）に差し替える。"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Protocol, Sequence

from .compare import ResultTable


class QueryError(RuntimeError):
    """クエリが失敗した（構文の誤り・権限・上限超えなど）。"""


@dataclass(frozen=True)
class QueryRun:
    result: ResultTable
    job_id: str | None = None
    bytes_processed: int | None = None
    bytes_billed: int | None = None
    slot_ms: int | None = None
    cache_hit: bool | None = None


class Warehouse(Protocol):
    project: str

    def run_query(self, sql: str) -> QueryRun:
        """SQL を実行して、結果とジョブの統計を返す。失敗したら QueryError。"""
        ...

    def insert_rows(self, table: str, rows: Sequence[dict[str, Any]]) -> None:
        """`dataset.table` に行を追加する。"""
        ...


class BigQueryWarehouse:
    """google-cloud-bigquery で動く本物。認証は ADC（impersonation を含む）に任せる。

    - キャッシュは使わない（スキャン量を正しく取るため。設計ノート「リスク・未確認の点」）
    - maximum_bytes_billed で1ジョブの上限をかける
    """

    def __init__(
        self,
        project: str,
        location: str = "US",
        maximum_bytes_billed: int | None = 10 * 1024**3,
        labels: dict[str, str] | None = None,
        credentials=None,
    ) -> None:
        from google.cloud import bigquery  # テストで読み込まずに済むようにここで import

        self._bq = bigquery
        self.project = project
        self.location = location
        self.maximum_bytes_billed = maximum_bytes_billed
        self.labels = labels or {"app": "dbt-gcp-eval"}
        self._client = bigquery.Client(project=project, location=location, credentials=credentials)

    def run_query(self, sql: str) -> QueryRun:
        from google.api_core import exceptions as gexc

        config = self._bq.QueryJobConfig(
            use_query_cache=False,
            maximum_bytes_billed=self.maximum_bytes_billed,
            labels=self.labels,
        )
        try:
            job = self._client.query(sql, job_config=config)
            rows = job.result()
        except gexc.GoogleAPICallError as e:
            raise QueryError(getattr(e, "message", None) or str(e)) from e
        columns = [f.name for f in (rows.schema or [])]
        data = [tuple(r.values()) for r in rows]
        return QueryRun(
            result=ResultTable.of(columns, data),
            job_id=job.job_id,
            bytes_processed=job.total_bytes_processed,
            bytes_billed=job.total_bytes_billed,
            slot_ms=job.slot_millis,
            cache_hit=job.cache_hit,
        )

    def insert_rows(self, table: str, rows: Sequence[dict[str, Any]]) -> None:
        errors = self._client.insert_rows_json(f"{self.project}.{table}", list(rows))
        if errors:
            raise RuntimeError(f"{table} への書き込みに失敗: {errors}")
