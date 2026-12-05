terraform {
  required_version = ">= 1.9" # 変数の validation で別の変数を参照するため

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
  }

  # 短期間の検証なので state はローカルに置く（git には入れない）
  backend "local" {}
}

provider "google" {
  region = var.region
}

# google_billing_budget 用。ユーザーの ADC で Billing Budgets API を呼ぶと
# クォータプロジェクトが必要になるため、検証用プロジェクトを請求先に使う。
provider "google" {
  alias                 = "billing"
  user_project_override = true
  billing_project       = var.project_id
}
