# Knowledge Catalog（Dataplex）の用語集（business glossary）
#
# - 業務の定義（売上・キャンセル・タイムゾーン・どのカテゴリか など）は、この用語集にだけ置く。
#   用語の中身は glossary/terms.yaml に書く
# - 用語は公開層の Mart の列に紐づける（entry link の definition）。データエージェントは
#   Knowledge Catalog にある BigQuery テーブルの文脈として、列に紐づいた用語を読む
# - 用語集・カテゴリ・用語・列への紐づけは、すべて provider のリソースで作る（terraform_data は待ち合わせだけ）
# - KC なしの試行が終わるまでは enable_business_glossary = false のままにする。
#   false に戻して apply すると、紐づけ → 用語 → カテゴリ → 用語集の順に消え、KC なしを流し直せる

locals {
  glossary_spec = yamldecode(file("${path.module}/glossary/terms.yaml"))

  # enable_business_glossary = false のときは空にする（条件式だと型が揃わないので for の if で絞る）
  glossary_categories = {
    for id, c in local.glossary_spec.categories : id => c if var.enable_business_glossary
  }
  glossary_terms = {
    for id, t in local.glossary_spec.terms : id => {
      display_name = t.display_name
      category     = try(t.category, null)
      description  = trimspace(t.description)
      columns      = try(t.columns, [])
    } if var.enable_business_glossary
  }

  glossary_location = var.business_glossary_location
  glossary_parent   = "projects/${google_project.this.project_id}/locations/${local.glossary_location}/glossaries/${var.business_glossary_id}"

  # 用語 × 列の組。キーは「用語ID:データセット.テーブル.列」。紐づけるデータセットは変数で絞る
  glossary_links = {
    for pair in flatten([
      for term_id, t in local.glossary_terms : [
        for col in t.columns : {
          key     = "${term_id}:${col}"
          term_id = term_id
          column  = col
          parts   = split(".", col)
        }
      ]
      ]) : pair.key => {
      term_id = pair.term_id
      column  = pair.column
      n_parts = length(pair.parts)
      dataset = pair.parts[0]
      table   = try(pair.parts[1], "")
      field   = try(pair.parts[2], "")
    } if contains(var.business_glossary_link_datasets, pair.parts[0])
  }

  # テーブルごとの用語（データエージェントが1テーブルから読む用語は 10 個まで）
  glossary_terms_per_table = {
    for k, l in local.glossary_links : "${l.dataset}.${l.table}" => l.term_id...
  }

  # entry link type の definition。ドキュメントの表記は projects/dataplex-types/locations/global/entryLinkTypes/definition。
  # entry link は変更できない（差分が出ると作り直しになる）ので、API が返す形に合わせて、
  # provider の受け入れテストと同じプロジェクト番号の形で書く（apply 後、2回目の plan で差分がないことを確かめる）
  dataplex_types_project_number = "655216118709"
  definition_entry_link_type    = "projects/${local.dataplex_types_project_number}/locations/global/entryLinkTypes/definition"

  # BigQuery のエントリは、データセットと同じロケーション（US → us）の @bigquery entry group にある
  bigquery_entry_location = lower(var.location)
}

resource "google_dataplex_glossary" "business" {
  count = var.enable_business_glossary ? 1 : 0

  project      = google_project.this.project_id
  location     = local.glossary_location
  glossary_id  = var.business_glossary_id
  display_name = "dbt-gcp-enhance 業務用語集"
  description  = "dbt-gcp-enhance の EC データの業務の定義（売上・注文・カテゴリ・会員など）。用語は公開層の Mart の列に紐づける"
  labels       = var.labels

  depends_on = [google_project_service.this]
}

resource "google_dataplex_glossary_category" "business" {
  for_each = local.glossary_categories

  project      = google_project.this.project_id
  location     = local.glossary_location
  glossary_id  = google_dataplex_glossary.business[0].glossary_id
  parent       = local.glossary_parent
  category_id  = each.key
  display_name = each.value.display_name
  description  = each.value.description
  labels       = var.labels
}

resource "google_dataplex_glossary_term" "business" {
  for_each = local.glossary_terms

  project      = google_project.this.project_id
  location     = local.glossary_location
  glossary_id  = google_dataplex_glossary.business[0].glossary_id
  parent       = each.value.category == null ? local.glossary_parent : "${local.glossary_parent}/categories/${google_dataplex_glossary_category.business[each.value.category].category_id}"
  term_id      = each.key
  display_name = each.value.display_name
  description  = each.value.description
  labels       = var.labels

  lifecycle {
    # description の上限は 1KB（UTF-8）。base64 の長さからバイト数を見る（1023 バイト以下）
    precondition {
      condition     = length(base64encode(each.value.description)) <= 1364
      error_message = "用語 ${each.key} の description が 1KB を超えています。glossary/terms.yaml で短くしてください。"
    }
  }
}

# 用語を作ってから、用語のエントリ（@dataplex）ができるまで少しかかる。
# provider の例（time_sleep 45s）にならい、紐づけの前に待つ。用語が増えたら待ち直す
resource "terraform_data" "glossary_term_sync_wait" {
  count = var.enable_business_glossary ? 1 : 0

  triggers_replace = sort(keys(google_dataplex_glossary_term.business))

  provisioner "local-exec" {
    command = "sleep 60"
  }
}

# 用語 → BigQuery の列の紐づけ。
# entry link は、紐づけ先（テーブル）のエントリと同じプロジェクト・ロケーション・entry group（@bigquery）に作る。
# テーブルは dbt build の後にしかないので、KC なしの試行が終わって dbt build した後に有効にする
resource "google_dataplex_entry_link" "glossary_column" {
  for_each = local.glossary_links

  project         = google_project.this.number
  location        = local.bigquery_entry_location
  entry_group_id  = "@bigquery"
  entry_link_id   = "glossary-${substr(sha1(each.key), 0, 20)}"
  entry_link_type = local.definition_entry_link_type

  # 紐づけ元: テーブルのエントリと列（path = Schema.列名）
  entry_references {
    name = "projects/${google_project.this.number}/locations/${local.bigquery_entry_location}/entryGroups/@bigquery/entries/bigquery.googleapis.com/projects/${google_project.this.project_id}/datasets/${each.value.dataset}/tables/${each.value.table}"
    path = "Schema.${each.value.field}"
    type = "SOURCE"
  }

  # 紐づけ先: 用語のエントリ
  entry_references {
    name = "projects/${google_project.this.number}/locations/${local.glossary_location}/entryGroups/@dataplex/entries/projects/${google_project.this.number}/locations/${local.glossary_location}/glossaries/${var.business_glossary_id}/terms/${google_dataplex_glossary_term.business[each.value.term_id].term_id}"
    type = "TARGET"
  }

  lifecycle {
    precondition {
      condition     = each.value.n_parts == 3
      error_message = "glossary/terms.yaml の列 ${each.value.column} は「データセット.テーブル.列」の形で書いてください。"
    }
    precondition {
      condition     = length(distinct(local.glossary_terms_per_table["${each.value.dataset}.${each.value.table}"])) <= 10
      error_message = "テーブル ${each.value.dataset}.${each.value.table} に紐づく用語が 10 個を超えています（データエージェントが読むのは 10 個まで）。"
    }
  }

  depends_on = [terraform_data.glossary_term_sync_wait]
}

# 採点用 SA（データエージェントを呼ぶ）が Knowledge Catalog の文脈を読めるようにする。
# エージェントが呼び出し元の権限で用語集を読むかは apply 後に確かめる。KC ありの間だけ付ける
resource "google_project_iam_member" "eval_catalog_viewer" {
  count = var.enable_business_glossary ? 1 : 0

  project = google_project.this.project_id
  role    = "roles/dataplex.catalogViewer"
  member  = local.sa_members["eval"]
}
