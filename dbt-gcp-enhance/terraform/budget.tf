# 検証用プロジェクトに絞った予算アラート。50% / 90% / 100% で請求先アカウントの管理者に通知する
resource "google_billing_budget" "this" {
  provider = google.billing

  billing_account = var.billing_account
  display_name    = "${var.project_id} budget"

  budget_filter {
    projects = ["projects/${google_project.this.number}"]
  }

  amount {
    specified_amount {
      currency_code = var.budget_currency
      units         = tostring(var.budget_amount)
    }
  }

  dynamic "threshold_rules" {
    for_each = [0.5, 0.9, 1.0]
    content {
      threshold_percent = threshold_rules.value
    }
  }

  depends_on = [google_project_service.this]
}
