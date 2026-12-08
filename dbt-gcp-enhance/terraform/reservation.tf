# GQL を使うには Enterprise 以上の予約が要る。課金が一番大きいので、計測する期間だけ作る。
# enable_enterprise_reservation = false で apply すると、予約と割り当ての2つだけが消える（クリーンアップ手順 A）
resource "google_bigquery_reservation" "enterprise" {
  count = var.enable_enterprise_reservation ? 1 : 0

  project  = google_project.this.project_id
  name     = "enterprise-gql"
  location = var.location
  edition  = "ENTERPRISE"

  # ベースラインは 0。使ったぶんだけ autoscale で増える
  slot_capacity     = 0
  ignore_idle_slots = false

  autoscale {
    max_slots = var.reservation_max_slots
  }

  depends_on = [google_project_service.this]
}

resource "google_bigquery_reservation_assignment" "enterprise" {
  count = var.enable_enterprise_reservation ? 1 : 0

  project     = google_project.this.project_id
  location    = var.location
  reservation = google_bigquery_reservation.enterprise[0].id
  assignee    = "projects/${google_project.this.project_id}"
  job_type    = "QUERY"
}
