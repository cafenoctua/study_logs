# Knowledge Catalog（Dataplex）への dbt メタデータの取り込み
#
# - 取り込み先の entry group と、変換後の JSON を置くステージング用バケットは Terraform のリソースで作る
# - 取り込みそのもの（gcloud dataplex dbt metadata-jobs create）には Terraform のリソースがないので、
#   terraform_data の local-exec で包む。destroy 時は取り込んだエントリを消す
# - dbt の成果物（target/）ができるまでは enable_dbt_catalog_import = false のままにする

resource "google_dataplex_entry_group" "dbt" {
  project        = google_project.this.project_id
  location       = var.catalog_location
  entry_group_id = var.catalog_entry_group_id
  description    = "dbt-gcp-enhance の dbt メタデータ（gcloud dataplex dbt metadata-jobs で取り込む）"

  depends_on = [google_project_service.this]
}

# 取り込みジョブが dbt_metadata.jsonl を置いて読むためのステージング用バケット
resource "google_storage_bucket" "dbt_catalog_staging" {
  project                     = google_project.this.project_id
  name                        = "${var.project_id}-dbt-catalog-staging"
  location                    = upper(var.catalog_location)
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true

  lifecycle_rule {
    condition {
      age = 7
    }
    action {
      type = "Delete"
    }
  }

  depends_on = [google_project_service.this]
}

# Knowledge Catalog のサービスエージェントがステージングのファイルを読めるようにする
resource "google_storage_bucket_iam_member" "dataplex_agent_staging_reader" {
  bucket = google_storage_bucket.dbt_catalog_staging.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:service-${google_project.this.number}@gcp-sa-dataplex.iam.gserviceaccount.com"
}

locals {
  dbt_target_dir   = abspath("${path.module}/${var.dbt_artifacts_path}")
  dbt_manifest     = "${local.dbt_target_dir}/manifest.json"
  dbt_catalog_json = "${local.dbt_target_dir}/catalog.json"
}

resource "terraform_data" "dbt_catalog_import" {
  count = var.enable_dbt_catalog_import ? 1 : 0

  # dbt の成果物が変わったら取り込み直す
  triggers_replace = [
    filesha256(local.dbt_manifest),
    fileexists(local.dbt_catalog_json) ? filesha256(local.dbt_catalog_json) : "",
  ]

  # destroy 時の provisioner は self しか参照できないので、必要な値を input に持たせる
  input = {
    project     = google_project.this.project_id
    location    = google_dataplex_entry_group.dbt.location
    entry_group = google_dataplex_entry_group.dbt.entry_group_id
  }

  # 取り込みのジョブは 30 分を超えることがあり（約 500 エントリで 34 分）、gcloud の組み込みの待ちはその前に
  # メッセージなしで exit 1 になる（ジョブは成功していても apply が失敗し、tainted になる）。
  # --async で出し、状態を自分で読み直して待つ。読み直しの一時的な失敗（ネットワーク）では止めない
  provisioner "local-exec" {
    command = <<-EOT
      job="dbt-import-$(date +%Y%m%d%H%M%S)"
      gcloud dataplex dbt metadata-jobs create "$job" \
        --project="${google_project.this.project_id}" \
        --location="${google_dataplex_entry_group.dbt.location}" \
        --artifacts-path="${local.dbt_target_dir}" \
        --entry-group="${google_dataplex_entry_group.dbt.entry_group_id}" \
        --storage-uri="gs://${google_storage_bucket.dbt_catalog_staging.name}/dbt-imports/" \
        --async
      deadline=$(( $(date +%s) + ${var.dbt_catalog_import_timeout_minutes} * 60 ))
      while :; do
        state=$(gcloud dataplex metadata-jobs describe "$job" \
          --project="${google_project.this.project_id}" \
          --location="${google_dataplex_entry_group.dbt.location}" \
          --format='value(status.state)' 2>/dev/null || true)
        echo "$job: $${state:-（読めなかった）}"
        case "$state" in
          SUCCEEDED) exit 0 ;;
          FAILED | CANCELED | SUCCEEDED_WITH_ERRORS) exit 1 ;;
        esac
        if [ "$(date +%s)" -ge "$deadline" ]; then
          echo "$job が ${var.dbt_catalog_import_timeout_minutes} 分で終わらない" >&2
          exit 1
        fi
        sleep 30
      done
    EOT
  }

  # 取り込んだエントリを消す（entry group 自体は、この後に Terraform が消す）
  # - entry group 自身のエントリ（entryType が entrygroup）は Dataplex が持つもので消せないので除く
  # - 親のエントリを消すと子のエントリも消えることがあり、一覧を取ったあとに消えたものは notFound になる。
  #   1件ずつの失敗では止めず、最後にまだ残っている dbt のエントリがあれば失敗にする
  provisioner "local-exec" {
    when    = destroy
    command = <<-EOT
      list() {
        gcloud dataplex entries list \
          --project="${self.input.project}" \
          --location="${self.input.location}" \
          --entry-group="${self.input.entry_group}" \
          --format='value(name.basename(),entryType.basename())' |
          awk '$2 != "entrygroup" { print $1 }'
      }
      for e in $(list); do
        gcloud dataplex entries delete "$e" \
          --project="${self.input.project}" \
          --location="${self.input.location}" \
          --entry-group="${self.input.entry_group}" \
          --quiet >/dev/null 2>&1 || true
      done
      left=$(list | wc -l | tr -d ' ')
      echo "残っている dbt のエントリ: $left"
      test "$left" -eq 0
    EOT
  }

  depends_on = [google_storage_bucket_iam_member.dataplex_agent_staging_reader]
}
