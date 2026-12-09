"""認証。ADC をそのまま使うか、ADC の人として sa-eval を impersonate する。

`gcloud auth application-default login --impersonate-service-account` で ADC そのものを
sa-eval にすると、同じ ADC を使う dbt（profiles.yml で sa-dbt を impersonate）が動かなくなる。
そのため ADC は人のままにして、このプロセスの中だけで sa-eval を impersonate できるようにする。
"""

from __future__ import annotations

SCOPES = ["https://www.googleapis.com/auth/cloud-platform"]


def credentials(impersonate: str | None, project: str | None):
    """impersonate が空なら None（各クライアントが ADC を使う）。あれば sa の短命トークンを返す。

    quota project は検証用プロジェクトにする（人の ADC の quota project では API が有効でないことがある）。
    """
    if not impersonate:
        return None
    import google.auth
    from google.auth import impersonated_credentials

    source, _ = google.auth.default(scopes=SCOPES)
    return impersonated_credentials.Credentials(
        source_credentials=source,
        target_principal=impersonate,
        target_scopes=SCOPES,
        quota_project_id=project,
    )
