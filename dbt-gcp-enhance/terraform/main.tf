# 検証専用のプロジェクト。最後に terraform destroy でプロジェクトごと消す
resource "google_project" "this" {
  project_id      = var.project_id
  name            = var.project_name
  billing_account = var.billing_account
  org_id          = var.org_id
  folder_id       = var.folder_id
  labels          = var.labels

  deletion_policy = "DELETE"
}

locals {
  services = toset([
    "bigquery.googleapis.com",
    "bigqueryreservation.googleapis.com",
    "dataplex.googleapis.com",
    "datalineage.googleapis.com",
    "geminidataanalytics.googleapis.com",
    "cloudaicompanion.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "billingbudgets.googleapis.com",
    "storage.googleapis.com",
  ])
}

resource "google_project_service" "this" {
  for_each = local.services

  project = google_project.this.project_id
  service = each.value

  # プロジェクトごと消すので、API を個別に無効化しない
  disable_on_destroy = false
}
