locals {
  # データセットごとに、誰が書けて誰が読めるかを決める。
  # - src / truth は、データ生成スクリプト（scripts/data）を人のアカウントで実行して作る
  # - dbt（sa-dbt）は src を読み、モデルのデータセットにだけ書く。正解（truth）には触れない
  # - 採点（sa-eval）はモデルと正解を読み、eval にだけ書く
  datasets = {
    src = {
      description = "ダミーソース（CRM / OMS / PIM）と罠のパラメータ"
      sa_editors  = []
      sa_viewers  = ["dbt"]
    }
    truth = {
      description = "正解テーブル"
      sa_editors  = []
      sa_viewers  = ["eval"]
    }
    c1_star = {
      description = "C0 と C1 で共有するスター"
      sa_editors  = ["dbt"]
      sa_viewers  = ["eval"]
    }
    raw_vault = {
      description = "Raw Vault（C2・C3 で共有。会員の部分は C4 も使う）"
      sa_editors  = ["dbt"]
      sa_viewers  = ["eval"]
    }
    c2_graph = {
      description = "C2: Raw Vault の上に直接張る Graph と履歴 view"
      sa_editors  = ["dbt"]
      sa_viewers  = ["eval"]
    }
    c3_mart = {
      description = "C3: Information Mart + Measures + Graph"
      sa_editors  = ["dbt"]
      sa_viewers  = ["eval"]
    }
    c4_mart = {
      description = "C4: 選択的 Vault からの Mart + Measures + Graph"
      sa_editors  = ["dbt"]
      sa_viewers  = ["eval"]
    }
    eval = {
      description = "採点結果と AI の試行ログ"
      sa_editors  = ["eval"]
      sa_viewers  = []
    }
  }
}

resource "google_bigquery_dataset" "this" {
  for_each = local.datasets

  project     = google_project.this.project_id
  dataset_id  = each.key
  location    = var.location
  description = each.value.description
  labels      = var.labels

  # 中身（dbt が作ったテーブル・view・Graph）ごと消す
  delete_contents_on_destroy = true

  depends_on = [google_project_service.this]
}
