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

  provisioner "local-exec" {
    command = <<-EOT
      gcloud dataplex dbt metadata-jobs create "dbt-import-$(date +%Y%m%d%H%M%S)" \
        --project="${google_project.this.project_id}" \
        --location="${google_dataplex_entry_group.dbt.location}" \
        --artifacts-path="${local.dbt_target_dir}" \
        --entry-group="${google_dataplex_entry_group.dbt.entry_group_id}" \
        --storage-uri="gs://${google_storage_bucket.dbt_catalog_staging.name}/dbt-imports/"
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
