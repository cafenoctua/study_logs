import google.auth
from google.auth import impersonated_credentials

from dbt_gcp_eval import cli
from dbt_gcp_eval.auth import credentials


def test_no_impersonation_means_adc():
    assert credentials(None, "p") is None
    assert credentials("", "p") is None


def test_impersonation_wraps_adc(monkeypatch):
    source = object()
    monkeypatch.setattr(google.auth, "default", lambda scopes=None: (source, "quota-of-user"))
    seen = {}

    def fake(**kw):
        seen.update(kw)
        return "imp"

    monkeypatch.setattr(impersonated_credentials, "Credentials", fake)
    assert credentials("sa-eval@p.iam.gserviceaccount.com", "p") == "imp"
    assert seen["source_credentials"] is source
    assert seen["target_principal"] == "sa-eval@p.iam.gserviceaccount.com"
    assert seen["quota_project_id"] == "p"


def test_cli_flag_and_env(monkeypatch):
    monkeypatch.setenv("IMPERSONATE_SERVICE_ACCOUNT", "from-env@p.iam.gserviceaccount.com")
    p = cli.build_parser() if hasattr(cli, "build_parser") else None
    if p is None:
        import argparse

        p = argparse.ArgumentParser()
        cli._add_common(p)
        args = p.parse_args(["--project", "p"])
    else:
        args = p.parse_args(["accuracy", "--project", "p"])
    assert args.impersonate_service_account == "from-env@p.iam.gserviceaccount.com"
