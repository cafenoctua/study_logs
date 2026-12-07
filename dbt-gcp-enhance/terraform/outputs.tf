output "project_id" {
  description = "検証用プロジェクトの ID"
  value       = google_project.this.project_id
}

output "project_number" {
  description = "検証用プロジェクトの番号"
  value       = google_project.this.number
}

output "dataset_ids" {
  description = "データセット ID（キー = 論理名）"
  value       = { for k, ds in google_bigquery_dataset.this : k => ds.dataset_id }
}

output "sa_dbt_email" {
  description = "dbt 実行用 SA のメールアドレス"
  value       = google_service_account.this["dbt"].email
}

output "sa_eval_email" {
  description = "採点用 SA のメールアドレス"
  value       = google_service_account.this["eval"].email
}

output "reservation_id" {
  description = "Enterprise 予約の ID（enable_enterprise_reservation = false のときは null）"
  value       = one(google_bigquery_reservation.enterprise[*].id)
}

output "catalog_entry_group" {
  description = "dbt メタデータの取り込み先の entry group"
  value       = google_dataplex_entry_group.dbt.id
}

output "catalog_staging_bucket" {
  description = "dbt メタデータ取り込みのステージング用バケット"
  value       = google_storage_bucket.dbt_catalog_staging.name
}
