import pytest

from dbt_gcp_eval.knowledge_catalog import DataplexKcChecker, KcSettings


class FakeResponse:
    def __init__(self, status_code, body=None):
        self.status_code = status_code
        self._body = body or {}
        self.text = str(body)

    def json(self):
        return self._body


class FakeSession:
    """URL → 応答の順番待ちの列。Google Cloud には接続しない。"""

    def __init__(self, routes):
        self.routes = {k: list(v) for k, v in routes.items()}
        self.calls = []

    def get(self, url, params=None, timeout=None):
        self.calls.append((url, dict(params or {})))
        for suffix, queue in self.routes.items():
            if url.endswith(suffix):
                return queue.pop(0) if len(queue) > 1 else queue[0]
        return FakeResponse(404)


EG = "projects/p/locations/us/entryGroups/dbt-metadata-ingestion"
GL = "projects/p/locations/global/glossaries/dbt-gcp-business"


def test_settings_defaults_and_overrides():
    s = KcSettings.from_dict({})
    assert s.dbt_entry_group.name("p", "entryGroups") == EG
    assert s.glossary.name("p", "glossaries") == GL
    s2 = KcSettings.from_dict({"glossary": {"id": "other", "location": "global"}})
    assert s2.glossary.name("p", "glossaries") == "projects/p/locations/global/glossaries/other"
    assert s2.dbt_entry_group.id == "dbt-metadata-ingestion"


def test_observe_empty_catalog():
    checker = DataplexKcChecker("p", KcSettings(), session=FakeSession({}))
    state = checker.observe()
    assert (state.dbt_entry_count, state.glossary_exists) == (0, False)
    assert state.dbt_entry_group == EG and state.glossary == GL


def test_observe_populated_catalog_with_paging():
    session = FakeSession({
        f"{EG}/entries": [
            FakeResponse(
                200,
                {
                    "entries": [
                        {"name": "eg_entry", "entryType": "projects/655216118709/locations/global/entryTypes/entrygroup"},
                        {"name": "e1"},
                        {"name": "e2"},
                    ],
                    "nextPageToken": "t",
                },
            ),
            FakeResponse(200, {"entries": [{"name": "e3"}]}),
        ],
        GL: [FakeResponse(200, {"name": GL, "termCount": 7})],
    })
    state = DataplexKcChecker("p", KcSettings(), session=session).observe()
    assert (state.dbt_entry_count, state.glossary_exists, state.glossary_term_count) == (3, True, 7)
    assert session.calls[-1][1].get("pageToken") == "t"


def test_permission_error_is_raised():
    session = FakeSession({GL: [FakeResponse(403, {"error": "denied"})]})
    with pytest.raises(RuntimeError, match="403"):
        DataplexKcChecker("p", KcSettings(), session=session).observe()


def test_glossary_terms_reads_names_and_descriptions():
    gl = "projects/test-proj/locations/global/glossaries/dbt-gcp-business"
    session = FakeSession(
        {
            f"{gl}/terms": [
                FakeResponse(200, {"terms": [{"name": "t2", "displayName": "売上", "description": " 明細金額の合計。\n"}], "nextPageToken": "n"}),
                FakeResponse(200, {"terms": [{"name": "t1", "displayName": "CVR", "description": "購入者 / 閲覧者"}]}),
            ]
        }
    )
    checker = DataplexKcChecker("test-proj", KcSettings(), session=session)
    assert checker.glossary_terms() == [
        {"display_name": "CVR", "description": "購入者 / 閲覧者"},
        {"display_name": "売上", "description": "明細金額の合計。"},
    ]


def test_glossary_terms_empty_when_glossary_missing():
    gl = "projects/test-proj/locations/global/glossaries/dbt-gcp-business"
    checker = DataplexKcChecker("test-proj", KcSettings(), session=FakeSession({f"{gl}/terms": [FakeResponse(404, {})]}))
    assert checker.glossary_terms() == []
