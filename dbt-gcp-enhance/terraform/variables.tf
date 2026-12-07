variable "project_id" {
  description = "検証専用に作るプロジェクトの ID（全世界で一意。消してから30日間は再利用できない）"
  type        = string
}

variable "project_name" {
  description = "プロジェクトの表示名"
  type        = string
  default     = "dbt-gcp-enhance"
}

variable "billing_account" {
  description = "紐づける請求先アカウントの ID（例: 000000-000000-000000）"
  type        = string
}

variable "org_id" {
  description = "プロジェクトを置く組織の ID。folder_id と同時には指定できない。両方 null なら組織なし"
  type        = string
  default     = null
}

variable "folder_id" {
  description = "プロジェクトを置くフォルダの ID。org_id と同時には指定できない"
  type        = string
  default     = null

  validation {
    condition     = var.folder_id == null || var.org_id == null
    error_message = "org_id と folder_id は、どちらか一方だけを指定してください。"
  }
}

variable "region" {
  description = "provider のデフォルトリージョン（BigQuery のロケーションは location で指定する）"
  type        = string
  default     = "us-central1"
}

variable "location" {
  description = "BigQuery のロケーション。GA4 の公開データセットに合わせて US にする"
  type        = string
  default     = "US"
}

variable "operator_email" {
  description = "impersonation で SA を使う人のアカウント（user:）。serviceAccountTokenCreator を付ける"
  type        = string
}

variable "budget_amount" {
  description = "予算アラートの金額（budget_currency の単位、整数）"
  type        = number
}

variable "budget_currency" {
  description = "予算の通貨。請求先アカウントの通貨と同じにする"
  type        = string
  default     = "JPY"
}

variable "labels" {
  description = "プロジェクトとデータセットに付けるラベル"
  type        = map(string)
  default = {
    purpose = "dbt-gcp-enhance"
  }
}

variable "enable_enterprise_reservation" {
  description = "Enterprise の autoscale 予約を作るか。GQL を計測する期間だけ true にする"
  type        = bool
  default     = false
}

variable "reservation_max_slots" {
  description = "Enterprise 予約の autoscale の上限スロット数（50 の倍数）"
  type        = number
  default     = 50

  validation {
    condition     = var.reservation_max_slots > 0 && var.reservation_max_slots % 50 == 0
    error_message = "reservation_max_slots は 50 の倍数で指定してください。"
  }
}

variable "catalog_location" {
  description = "Knowledge Catalog の entry group とステージング用バケットのロケーション。BigQuery のデータセット（US）へのエントリリンクは同じリージョンのものしか張れない"
  type        = string
  default     = "us"
}

variable "catalog_entry_group_id" {
  description = "dbt メタデータの取り込み先の entry group の ID"
  type        = string
  default     = "dbt-metadata-ingestion"
}

variable "enable_dbt_catalog_import" {
  description = "dbt の成果物を Knowledge Catalog に取り込むか。dbt build と dbt parse --write-catalog の後に true にする"
  type        = bool
  default     = false
}

variable "dbt_artifacts_path" {
  description = "dbt の成果物（manifest.json など）のディレクトリ。このディレクトリからの相対パス"
  type        = string
  default     = "../dbt/target"
}
