# dbt

dbt Fusion のプロジェクト。実装は notes#109 の sub-issue（M1〜M10）。

- dbt Fusion 2.0.14 で確認（`require-dbt-version: >=2.0.0, <3.0.0`）。dbt Core では動かさない
- アダプタは BigQuery。ロケーションは `US`

## 動かし方

前提

- `terraform/` で検証用プロジェクトを作ってある（データセット・`sa-dbt`・IAM）
- `scripts/data/` で `src` にダミーソースを入れてある
- 自分のアカウントで `gcloud auth application-default login` 済み。`sa-dbt` を impersonation する権限（`roles/iam.serviceAccountTokenCreator`）は Terraform で付けてある

```sh
cd dbt-gcp-enhance/dbt

# Fusion のパス（PATH の dbt が Core のときは、こちらを明示して使う）
export DBT=~/.local/dbt-fusion/bin/dbt

export DBT_GCP_PROJECT=<検証用プロジェクトの ID>
cp profiles.yml.example profiles.yml   # profiles.yml は git に入れない
export DBT_PROFILES_DIR=.

$DBT debug       # 接続の確認
$DBT build       # フェーズ A（GA4 + OMS + PIM）

# フェーズ B（scripts/data/90_load_crm_phase_b.sql で CRM を投入したあと）
$DBT build --vars '{phase_b: true}'
```

- 認証は ADC（`method: oauth`）+ `impersonate_service_account`。SA の鍵は作らない
- プロジェクトは環境変数 `DBT_GCP_PROJECT` で渡す。SA は `sa-dbt@<project>.iam.gserviceaccount.com`
- 1クエリの課金上限は `maximum_bytes_billed: 10 GB`（`profiles.yml.example`）

## データセットの使い方

dbt はデータセットを作らない。Terraform で作り、`sa-dbt` に dataEditor を渡した5つだけに書く。

| データセット | dbt が置くもの |
|---|---|
| `src` | （読むだけ）ダミーソース |
| `c1_star` | staging（`stg_*`）、C0/C1 のスター |
| `raw_vault` | Raw Vault（C2/C3、C4 の会員） |
| `c2_graph` | C2 の Graph と履歴 view |
| `c3_mart` | C3 の Mart と Graph |
| `c4_mart` | C4 の Mart と Graph |

- `generate_schema_name` を上書きして、`schema` に書いた名前をそのままデータセット名に使う（`<target>_<schema>` の連結をしない）
- `vars.allowed_datasets` にないデータセットを指定すると、parse の時点でエラーになる
- staging 用のデータセットはないので、staging は `c1_star` に `stg_` の名前で置く（C0/C1/C4 で共有する内部層）
- テストの既定の出力先（`dbt_test__audit`）も `c1_star` に向けている。`store_failures` は使わない

## モデル

| ディレクトリ | 中身 | 実体 |
|---|---|---|
| `models/staging/ga4/` | `stg_ga4_events`（1イベント）、`stg_ga4_event_items`（イベント × 商品）、`stg_ga4_sessions`（1セッション） | table（GA4 の再スキャンを避ける） |
| `models/staging/oms/` | `stg_oms_orders`・`stg_oms_order_lines`・`stg_oms_returns` | view |
| `models/staging/pim/` | `stg_pim_products`（現在）・`stg_pim_product_history`（届いた履歴の行。今の正は `is_current_record`） | view |
| `models/staging/crm/` | `stg_crm_members`・`stg_crm_member_devices`（フェーズ B。`phase_b: true` のときだけ有効） | view |

- GA4 の無効値（空文字・`<Other>`・`(not set)`）は NULL にする（`macros/ga4.sql`。`scripts/data/11_ga4_base.sql` と同じ条件）
- 日付は America/Los_Angeles で切る（GA4 の `event_date` と合わせる）

## ネットにつながずに確かめる

profiles に仮のプロジェクト ID を入れて、parse と compile だけを流せる。BigQuery には接続しない。

```sh
DBT_GCP_PROJECT=dummy-project $DBT parse
DBT_GCP_PROJECT=dummy-project $DBT compile --static-analysis baseline   # スキーマを取りに行かない。SQL の構文エラーは warning で出る
```

- baseline では列名・型は確かめられない（ソースのスキーマを取りに行かないため）。列の誤りは実際の `dbt build` で見つける
