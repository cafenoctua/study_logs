# SA の鍵は作らない。ローカルからは ADC + impersonation で使う
resource "google_service_account" "this" {
  for_each = {
    dbt  = "dbt の実行用"
    eval = "採点と Conversational Analytics API の呼び出し用"
  }

  project      = google_project.this.project_id
  account_id   = "sa-${each.key}"
  display_name = "sa-${each.key}"
  description  = each.value

  depends_on = [google_project_service.this]
}

locals {
  sa_members = { for k, sa in google_service_account.this : k => sa.member }

  # プロジェクト単位で渡すのはジョブの実行権限など最小限だけ。
  # bigquery.user / dataEditor / admin はデータセットを作れてしまうので渡さない
  project_roles = {
    "dbt-jobUser" = { sa = "dbt", role = "roles/bigquery.jobUser" }
    # dbt Fusion（v2）は結果の取得に BigQuery Storage Read API を使うので必須。データセットは作れない
    "dbt-readSessionUser" = { sa = "dbt", role = "roles/bigquery.readSessionUser" }
    # dbt parse --write-catalog が region-us.INFORMATION_SCHEMA.TABLE_STORAGE を読むのに、プロジェクト単位の
    # bigquery.tables.list が要る（ないと catalog.json が空になる）。テーブルの中身は読めず、データセットも作れない
    "dbt-metadataViewer"          = { sa = "dbt", role = "roles/bigquery.metadataViewer" }
    "eval-jobUser"                = { sa = "eval", role = "roles/bigquery.jobUser" }
    "eval-dataAgentStatelessUser" = { sa = "eval", role = "roles/geminidataanalytics.dataAgentStatelessUser" }
    # 構成ごとのデータエージェントを作り（agents-sync）、chat で呼ぶ
    "eval-dataAgentCreator" = { sa = "eval", role = "roles/geminidataanalytics.dataAgentCreator" }
    "eval-dataAgentUser"    = { sa = "eval", role = "roles/geminidataanalytics.dataAgentUser" }
    # 試行の前に Knowledge Catalog の状態（dbt の取り込みエントリ・用語集の有無）を読む
    "eval-catalogViewer" = { sa = "eval", role = "roles/dataplex.catalogViewer" }
  }

  dataset_roles = merge(
    {
      for pair in flatten([
        for ds, cfg in local.datasets : [for sa in cfg.sa_editors : { ds = ds, sa = sa }]
      ]) : "${pair.ds}-${pair.sa}-editor" => { ds = pair.ds, sa = pair.sa, role = "roles/bigquery.dataEditor" }
    },
    {
      for pair in flatten([
        for ds, cfg in local.datasets : [for sa in cfg.sa_viewers : { ds = ds, sa = sa }]
      ]) : "${pair.ds}-${pair.sa}-viewer" => { ds = pair.ds, sa = pair.sa, role = "roles/bigquery.dataViewer" }
    },
  )
}

resource "google_project_iam_member" "sa" {
  for_each = local.project_roles

  project = google_project.this.project_id
  role    = each.value.role
  member  = local.sa_members[each.value.sa]
}

resource "google_bigquery_dataset_iam_member" "sa" {
  for_each = local.dataset_roles

  project    = google_project.this.project_id
  dataset_id = google_bigquery_dataset.this[each.value.ds].dataset_id
  role       = each.value.role
  member     = local.sa_members[each.value.sa]
}

# 自分のアカウントから両方の SA を impersonation できるようにする
resource "google_service_account_iam_member" "operator_token_creator" {
  for_each = google_service_account.this

  service_account_id = each.value.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "user:${var.operator_email}"
}
