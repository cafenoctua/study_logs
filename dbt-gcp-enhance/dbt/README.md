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
| `models/staging/pim/` | `stg_pim_products`（現在）・`stg_pim_product_history`（届いた履歴の行。今の正は `is_current_record`）・`stg_pim_product_versions`（版ごとの今の正） | view |
| `models/staging/crm/` | `stg_crm_members`・`stg_crm_member_devices`（フェーズ B。`phase_b: true` のときだけ有効） | view |
| `models/marts/c1_star/` | C0/C1 で共有するスター（下記） | table（contract enforced） |
| `snapshots/` | `dim_product_scd2`（`c1_star`） | snapshot |
| `analyses/c0/` | C0（素の SQL）で問いを解く SQL。`dbt compile` で展開を確かめる | — |
| `models/smoke/` | `property_graph` の動作確認（`smoke_property_graph: true` のときだけ有効） | property_graph / table |

- GA4 の無効値（空文字・`<Other>`・`(not set)`）は NULL にする（`macros/ga4.sql`。`scripts/data/11_ga4_base.sql` と同じ条件）
- 日付は America/Los_Angeles で切る（GA4 の `event_date` と合わせる）

## C0/C1 のスター（`c1_star`）

C0（素の SQL）と C1（Measures）で同じテーブルを使う。C1 = C0 + `property_graph`（M4 で生成する）。

| モデル | grain（1行 =） | 主なキー |
|---|---|---|
| `fct_orders` | 1注文 | `order_id`。`session_key` → `fct_sessions`、`order_date` → `dim_date` |
| `fct_order_lines` | 1注文の1明細 | `order_line_id`。`order_id` → `fct_orders`、`product_id` → `dim_product`、`product_version_key` → `dim_product_scd2` |
| `fct_returns` | 1返品 | `return_id`。`order_line_id` → `fct_order_lines` |
| `fct_sessions` | 1セッション（端末単位） | `session_key` |
| `dim_date` | 1日（2020-01-01〜2021-12-31） | `date_day` |
| `dim_product` | 1商品（現在の状態） | `product_id` |
| `dim_product_scd2` | 1商品の1版 × dbt が取り込んだ時点（snapshot） | `product_version_key`（`dbt_valid_to IS NULL` の行で一意） |
| `dim_member` | （フェーズ B。M10 で足す。今は無効） | |

- grain は各モデルの description の先頭と `meta.grain` に書いてある
- 公開層なので model contract を enforced にし、主キーの制約（BigQuery では NOT ENFORCED）を付けた。snapshot には contract を付けられないのでテストだけ
- 売上などの業務の定義はここには書かない（下の「description の書き方」）
- カテゴリは2通り
  - 現在のカテゴリ: `product_id` → `dim_product`
  - 注文した時点のカテゴリ: `product_version_key` → `dim_product_scd2`（`dbt_valid_to IS NULL`）
- `dim_product_scd2` は `stg_pim_product_versions` の snapshot（`strategy: timestamp`、`updated_at: recorded_at`）
  - 業務上の有効期間は `valid_from` / `valid_to`（PIM の版）
  - `dbt_valid_from` / `dbt_valid_to` は、その版の内容を dbt が知っていた期間。あとから届く訂正で切り替わる
- K1 を C0 で解く SQL: `analyses/c0/k1_daily_category_sales.sql`

## description の書き方

description は `persist_docs` で BigQuery に書き込まれ、Knowledge Catalog にも取り込まれる。
業務の定義は **Knowledge Catalog の用語集にだけ** 置く（Terraform の `glossary.tf`。別の PR で足す）。
検証では Knowledge Catalog の有無で Gemini の正答率を比べるので、ほかの経路から業務の定義が漏れないようにする。

- 書く: そのテーブル・列が何か
  - grain（1行 = 何か）、キー、どのテーブルにつながるか
  - 単位・通貨・タイムゾーン（値がどう表されているか）
  - ソース（どのシステムのどの値か）と、値の意味・計算式（例: `unit_price × quantity`）
- 書かない: 業務の定義
  - 売上・純売上・CVR などの指標をどう計算するか、どの列を使うか
  - 何を除くか・含めるか（キャンセル・テスト注文・返品の扱い）
  - 業務の日付をどのタイムゾーンで切るか
  - 指標にどのカテゴリ（現在か、注文した時点か）を使うか
  - 「売上の正は OMS」のような、どのソースを正とするか
- 対象は models・sources・snapshots の description と、view になるモデルの SQL のコメント（view の定義として BigQuery に残る）。`analyses/` のコメントにも書かない

## property_graph materialization

Property Graph（BigQuery Graph と Measures）を dbt のモデルとして作る（`macros/materializations/property_graph.sql`）。

### 約束（Graph の生成スクリプトもこれに合わせる）

- config は `materialized='property_graph'` と `static_analysis='off'` の2つ
  - Fusion の静的解析は `CREATE PROPERTY GRAPH` の構文を知らない（baseline でも `NODE` で構文エラーの warning になる）ので、モデル単位でオフにする
  - 付け忘れても baseline（既定）では warning が出るだけで compile は通る（試した）。strict では失敗するので必ず付ける
- モデルの SQL 本体は、`CREATE PROPERTY GRAPH <name>` に続くグラフの定義そのもの
  - `NODE TABLES (` で始め、必要なら `EDGE TABLES (` を続ける（エッジがなければ省いてよい）
  - 本体はそのまま包むだけ。先頭に SQL コメント行（`-- generated ...`）があってもよい
  - `MEASURE(...)` を持つノードでは `PROPERTIES ARE ALL COLUMNS` と一緒に書けない（BigQuery の制約）。`PROPERTIES ( col, ..., MEASURE(SUM(x)) AS m )` と列を明示する
  - テーブルは `{{ ref('model') }}` で参照する（Graph も DAG と lineage に載る）
  - `ref()` は `` `project`.`dataset`.`table` `` に展開されるので、ノード・エッジには `AS <ラベル>` を付け、`REFERENCES` ではそのラベルを使う
- 実行するのは `CREATE OR REPLACE PROPERTY GRAPH {{ this }} <本体>` だけ。テーブルのデータは作らない
- 置き場所（データセット）は、ほかのモデルと同じく `schema` で指定する

```sql
{{ config(materialized='property_graph', static_analysis='off') }}

NODE TABLES (
  {{ ref('fct_order_lines') }} AS OrderLines
    KEY (order_line_id)
    PROPERTIES (order_line_id, order_id, quantity, MEASURE(SUM(quantity)) AS total_quantity),
  {{ ref('fct_orders') }} AS Orders
    KEY (order_id)
    PROPERTIES (order_id, MEASURE(COUNT(order_id)) AS order_count)
)
EDGE TABLES (
  {{ ref('fct_order_lines') }} AS OrderLineOrder
    KEY (order_line_id)
    SOURCE KEY (order_id) REFERENCES Orders (order_id)
    DESTINATION KEY (order_line_id) REFERENCES OrderLines (order_line_id)
    NO PROPERTIES
)
```

### GRAPH_EXPAND に渡すグラフ名

`GRAPH_EXPAND` はグラフ名を文字列で受け取るので、`{{ ref() }}` をそのまま渡せない。マクロ `graph_name(model_name)` を使う。

```sql
select Orders_order_date, AGG(OrderLines_total_quantity) as total_quantity
from GRAPH_EXPAND({{ graph_name('c1_graph') }})   -- 'my-project.c1_star.c1_graph' になる
group by Orders_order_date
```

- 中で `ref()` を呼ぶので、呼んだモデルは Graph のモデルに依存する（parse 後の manifest の `depends_on` で確認済み）
- `GRAPH_EXPAND` を使うモデルも `static_analysis='off'` にしておく（baseline では warning は出ないが、strict ではグラフの列を解決できないため）

### 動作確認用のモデル

`models/smoke/property_graph/` に、staging の注文・明細・商品で作る最小の Graph（`smoke_pg_order_lines`）と、
`GRAPH_EXPAND` + `AGG` で集計するモデル（`smoke_pg_expand`）がある。既定では無効。

```sh
$DBT build -s tag:smoke --vars '{smoke_property_graph: true}'
```

## ネットにつながずに確かめる

profiles に仮のプロジェクト ID を入れて、parse と compile だけを流せる。BigQuery には接続しない。

```sh
DBT_GCP_PROJECT=dummy-project $DBT parse
DBT_GCP_PROJECT=dummy-project $DBT compile --static-analysis baseline   # スキーマを取りに行かない。SQL の構文エラーは warning で出る
```

- baseline では列名・型は確かめられない（ソースのスキーマを取りに行かないため）。列の誤りは実際の `dbt build` で見つける
- model contract と SQL の列のずれも、baseline では検出されない（試した）。`--static-analysis strict` はソースのスキーマを BigQuery から取りに行くので、接続が要る
