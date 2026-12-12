"""Knowledge Catalog（旧 Dataplex）の状態を確かめる。テストでは偽物（KcChecker を満たすもの）に差し替える。

段階はリクエストでは切り替えられない（データエージェントは Knowledge Catalog にある文脈を自動で使う）ので、
流す前に Knowledge Catalog の状態を見て、段階と合わなければ止める。

- kc_off: dbt の entry group にエントリがない（entry group がなくてもよい）、かつ業務用語集がない
- kc_on:  dbt の entry group にエントリがある、かつ業務用語集がある
- kc_import: kc_on と同じ状態。加えて、業務用語集の用語をエージェントの glossary_terms に写す（gemini.py）

entry group と業務用語集の ID・ロケーションは harness.yaml の knowledge_catalog で決める（Terraform と揃える）。
"""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Any, Protocol

DATAPLEX_API = "https://dataplex.googleapis.com/v1"


@dataclass(frozen=True)
class ResourceRef:
    location: str
    id: str

    def name(self, project: str, collection: str) -> str:
        return f"projects/{project}/locations/{self.location}/{collection}/{self.id}"


@dataclass(frozen=True)
class KcSettings:
    """harness.yaml の knowledge_catalog。"""

    dbt_entry_group: ResourceRef = field(default_factory=lambda: ResourceRef("us", "dbt-metadata-ingestion"))
    glossary: ResourceRef = field(default_factory=lambda: ResourceRef("global", "dbt-gcp-business"))

    @classmethod
    def from_dict(cls, d: dict[str, Any]) -> "KcSettings":
        base = cls()
        eg = d.get("dbt_entry_group") or {}
        gl = d.get("glossary") or {}
        return cls(
            dbt_entry_group=ResourceRef(eg.get("location", base.dbt_entry_group.location), eg.get("id", base.dbt_entry_group.id)),
            glossary=ResourceRef(gl.get("location", base.glossary.location), gl.get("id", base.glossary.id)),
        )


@dataclass(frozen=True)
class KcState:
    """見えた Knowledge Catalog の状態（生の応答に残す）。"""

    dbt_entry_group: str
    dbt_entry_count: int
    glossary: str
    glossary_exists: bool
    glossary_term_count: int | None = None
    observed_at: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


class KcChecker(Protocol):
    def observe(self) -> KcState:
        """Knowledge Catalog の今の状態を返す。読めないときは例外。"""
        ...

    def glossary_terms(self) -> list[dict[str, str]]:
        """業務用語集の用語（display_name・description）を display_name の順で返す。用語集がなければ空。"""
        ...


class KcStateMismatch(RuntimeError):
    """Knowledge Catalog の状態が段階と合わない。"""


def stage_problems(populated: bool, state: KcState) -> list[str]:
    """段階が求める状態（populated = 入っているべきか）との食い違いを日本語で返す。空なら合っている。"""
    problems = []
    if populated:
        if state.dbt_entry_count == 0:
            problems.append(f"dbt の entry group {state.dbt_entry_group} にエントリがない（dbt のメタデータの取り込みが済んでいない）")
        if not state.glossary_exists:
            problems.append(f"業務用語集 {state.glossary} がない（Terraform で作る）")
    else:
        if state.dbt_entry_count > 0:
            problems.append(f"dbt の entry group {state.dbt_entry_group} にエントリが {state.dbt_entry_count} 件ある")
        if state.glossary_exists:
            problems.append(f"業務用語集 {state.glossary} がある")
    return problems


def require_stage_state(stage: str, populated: bool, state: KcState) -> None:
    problems = stage_problems(populated, state)
    if not problems:
        return
    if populated:
        hint = f"{stage} は、業務用語集と dbt のメタデータの取り込みを作ってから流してください。"
    else:
        hint = (
            "kc_off は、業務用語集と dbt のメタデータの取り込みを作る前に流します。"
            "すでに作ってしまった場合は、kc_off の試行をやり直すか、作ったものを消してから流してください。"
        )
    raise KcStateMismatch(f"段階 {stage} を流せない: Knowledge Catalog の状態が合わない。" + " / ".join(problems) + "。" + hint)


class DataplexKcChecker:
    """Dataplex の REST API（v1）を ADC で読む本物。読むだけで、何も作らない・消さない。

    - entry group のエントリ: GET {entry group}/entries（entry group がなければ 0 件とみなす。entry group 自身のエントリは数えない）
    - 業務用語集: GET {glossary}（なければ「ない」）
    """

    def __init__(self, project: str, settings: KcSettings, session=None, credentials=None) -> None:
        self.project = project
        self.settings = settings
        if session is None:
            import google.auth
            from google.auth.transport.requests import AuthorizedSession

            creds = credentials
            if creds is None:
                creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/cloud-platform"])
            session = AuthorizedSession(creds)
        self._session = session

    def _get(self, path: str, params: dict | None = None) -> dict | None:
        resp = self._session.get(f"{DATAPLEX_API}/{path}", params=params or {}, timeout=60)
        if resp.status_code == 404:
            return None
        if resp.status_code >= 400:
            raise RuntimeError(f"Knowledge Catalog を読めない（{resp.status_code}）: {path}: {resp.text[:500]}")
        return resp.json()

    def count_entries(self, entry_group: str) -> int:
        n, token = 0, None
        while True:
            params = {"pageSize": 500}
            if token:
                params["pageToken"] = token
            page = self._get(f"{entry_group}/entries", params)
            if page is None:
                return n
            # entry group を作ると、Dataplex がその entry group 自身のエントリ（entryType が entrygroup）を自動で作る。
            # これは dbt のメタデータではないので数えない
            n += sum(1 for e in page.get("entries") or [] if not str(e.get("entryType", "")).endswith("/entryTypes/entrygroup"))
            token = page.get("nextPageToken")
            if not token:
                return n

    def glossary_terms(self) -> list[dict[str, str]]:
        """GET {glossary}/terms。BigQuery の画面の「Knowledge Catalog の用語集を取り込む」と同じく、用語名と説明だけを使う。"""
        glossary = self.settings.glossary.name(self.project, "glossaries")
        terms, token = [], None
        while True:
            params = {"pageSize": 1000}
            if token:
                params["pageToken"] = token
            page = self._get(f"{glossary}/terms", params)
            if page is None:
                return []
            for t in page.get("terms") or []:
                terms.append({"display_name": t.get("displayName", ""), "description": (t.get("description") or "").strip()})
            token = page.get("nextPageToken")
            if not token:
                return sorted(terms, key=lambda t: t["display_name"])

    def observe(self) -> KcState:
        import datetime as dt

        eg = self.settings.dbt_entry_group.name(self.project, "entryGroups")
        gl = self.settings.glossary.name(self.project, "glossaries")
        glossary = self._get(gl)
        term_count = (glossary or {}).get("termCount")
        return KcState(
            dbt_entry_group=eg,
            dbt_entry_count=self.count_entries(eg),
            glossary=gl,
            glossary_exists=glossary is not None,
            glossary_term_count=int(term_count) if term_count is not None else None,
            observed_at=dt.datetime.now(dt.timezone.utc).isoformat(),
        )
