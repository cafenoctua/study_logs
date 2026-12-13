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
$DBT build       # フェーズ B（GA4 + OMS + PIM + CRM）。M9 から既定
```

- `vars.phase_b` は既定で true（`scripts/data/90_load_crm_phase_b.sql` で CRM を投入済み。M9 = cafenoctua/notes#129）
  - Fusion は `dbt_project.yml` の `+enabled` の `var()` に `vars:` の値を渡さない（`--vars` を付けないと `var()` の既定値になる）ので、`var('phase_b', true)` の既定値も true にした
  - Raw Vault の会員・C2 の会員のノード・C3 の `dim_member` と `person_key` は CRM を前提にするので、`--vars '{phase_b: false}'` では parse できない。フェーズ A の結果は M8 までのコミットで測ったもの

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
| `models/staging/crm/` | `stg_crm_members`・`stg_crm_member_devices`（フェーズ B。`phase_b: true`（既定）のときに有効。C1（M10）・Raw Vault が読む） | view |
| `models/marts/c1_star/` | C0/C1 で共有するスター（下記）。semantic model もここの YAML に書く | table（contract enforced） |
| `models/marts/c1_star/graph/` | C1 の Graph（`c1_graph`）。semantic model から生成する（手で編集しない） | property_graph |
| `snapshots/` | `dim_product_scd2`（`c1_star`）。スターからは `dim_product_version` を通して使う | snapshot |
| `analyses/c0/` | C0（素の SQL）で問いを解く SQL。`dbt compile` で展開を確かめる | — |
| `analyses/c1/` | C1（Graph の Measures）で問いを解く SQL（`GRAPH_EXPAND` + `AGG`） | — |
| `models/smoke/` | `property_graph` の動作確認（`smoke_property_graph: true` のときだけ有効） | property_graph / table |

- GA4 の無効値（空文字・`<Other>`・`(not set)`）は NULL にする（`macros/ga4.sql`。`scripts/data/11_ga4_base.sql` と同じ条件）
- 日付は America/Los_Angeles で切る（GA4 の `event_date` と合わせる）

## C0/C1 のスター（`c1_star`）

C0（素の SQL）と C1（Measures）で同じテーブルを使う。C1 = C0 + `property_graph`（`c1_graph`。下の「C1 の Graph」）。

| モデル | grain（1行 =） | 主なキー |
|---|---|---|
| `fct_orders` | 1注文 | `order_id`。`session_key` → `fct_sessions`、`order_date` → `dim_date`、`person_key` → `dim_member`（フェーズ B） |
| `fct_order_lines` | 1注文の1明細 | `order_line_id`。`order_id` → `fct_orders`、`product_id` → `dim_product`、`product_version_key` → `dim_product_version` |
| `fct_returns` | 1返品 | `return_id`。`order_line_id` → `fct_order_lines` |
| `fct_sessions` | 1セッション（端末単位） | `session_key` |
| `fct_item_views` | GA4 の1つの `view_item` イベントの1商品（端末単位） | `event_item_key`。`product_id` → `dim_product`、`session_key` → `fct_sessions` |
| `fct_category_device_activity` | 1カテゴリ × 1端末（データの全期間の集計） | `category_device_key`（`category\|user_pseudo_id`）。カテゴリは `dim_product.category` |
| `dim_date` | 1日（2020-01-01〜2021-12-31） | `date_day` |
| `dim_product` | 1商品（現在の状態） | `product_id` |
| `dim_product_version` | 1商品の1版（`dim_product_scd2` の `dbt_valid_to IS NULL` の行） | `product_version_key`。`product_id`（`dim_product` へのエッジは張らない） |
| `dim_product_scd2` | 1商品の1版 × dbt が取り込んだ時点（snapshot） | `product_version_key`（`dbt_valid_to IS NULL` の行で一意） |
| `dim_member` | 1人物（名寄せ後の会員。フェーズ B、M10 = cafenoctua/notes#130） | `person_key`（代表の会員 ID）。`fct_orders`・`fct_order_lines`・`fct_returns`・`fct_sessions` の `person_key` がつながる |

- grain は各モデルの description の先頭と `meta.grain` に書いてある
- 公開層なので model contract を enforced にし、主キーの制約（BigQuery では NOT ENFORCED）を付けた。snapshot には contract を付けられないのでテストだけ
- 売上などの業務の定義はここには書かない（下の「description の書き方」）
- カテゴリは2通り
  - 現在のカテゴリ: `product_id` → `dim_product`
  - 注文した時点のカテゴリ: `product_version_key` → `dim_product_version`（`dim_product_scd2` の `dbt_valid_to IS NULL` の行。版の有効期間は重ならない）
- `dim_product_scd2` は `stg_pim_product_versions` の snapshot（`strategy: timestamp`、`updated_at: recorded_at`）
  - 業務上の有効期間は `valid_from` / `valid_to`（PIM の版）
  - `dbt_valid_from` / `dbt_valid_to` は、その版の内容を dbt が知っていた期間。あとから届く訂正で切り替わる
- `dim_product_version.previous_list_price` は同じ商品の1つ前の版の定価（`LAG`）。定価が変わった版を、ウィンドウ関数なしで（Graph からも）見分けられる
- フェーズ A の問いを解く SQL: C0 は `analyses/c0/`（K1・K2・T1・T2）、C1 は `analyses/c1/`（K1・K2・G2・T1・T2）。結果は下の「BigQuery での確認」
- フェーズ B（M10）で `dim_member` と、ファクト4つの `person_key` を足した。形（列の順番・名寄せの規則・semantic model）は C3 に合わせた（`models/marts/c3_mart/README.md` の「フェーズ B」）。
  スターは CRM の staging（`stg_crm_members`・`stg_crm_member_devices`）を直接読む。G1・R1・R2 の SQL と結果は `models/marts/c4_mart/README.md` の「フェーズ B」

### K2・T1・T2 のための設計（cafenoctua/notes#124 の続き）

- K2（カテゴリ別の閲覧 → 購入）
  - `fct_item_views` は原子的なファクト（1行 = `view_item` の1商品）。C0 はこれと `fct_order_lines` を `dim_product` で引いて、カテゴリ × 端末で突き合わせる
  - 「同じカテゴリを閲覧し、かつ注文した端末」は、カテゴリ × 端末の粒度で2つのファクトの積集合を取らないと数えられない。
    Measures は各ノードを別々に集計するので、`fct_item_views` と `fct_order_lines` の Measures を共通のカテゴリでそろえても、閲覧した端末数と注文した端末数は出るが、両方の端末数は出ない
  - そこで、カテゴリ × 端末の集計ファクト `fct_category_device_activity` を足した。閲覧（`view_item_count`）・GA4 の purchase（`ga4_purchase_item_count`）・OMS の明細（`oms_order_line_count`、`oms_order_line_count_not_cancelled`）の数を持ち、
    指標は「どの数が 0 より大きい行か」を CASE で数える（`viewed_device_count`、`viewed_ordered_device_count`、`viewed_ordered_device_count_not_cancelled`、`viewed_ga4_purchased_device_count`）
  - カテゴリは `dim_product.category`（現在の値）で固定される。注文した時点のカテゴリで同じことをしたいときは、別の集計ファクトが要る
  - GA4 の purchase で数える指標と、キャンセルを含む指標も置いた（どれが CVR の購入者かは用語集に置く。罠は Graph でも残る）
- T1（注文した時点のカテゴリ）
  - snapshot には semantic model を置けず、`dim_product_scd2` は `product_version_key` で一意でもない（`dbt_valid_to` ごとに行がある）ので、`dbt_valid_to IS NULL` の行だけの `dim_product_version` を足した
  - `fct_order_lines → dim_product_version` のエッジを張った。`dim_product_version → dim_product` は張らない（明細から `dim_product` に2通りでたどり着き、列が分かれるため）
  - `fct_order_lines` も版を `dim_product_version` から引くようにした（`dbt_valid_to IS NULL` の条件を1か所にする）
- T2（定価の改定の前後の数量）
  - Measures で出せるのは「版ごとの数量」（`start_node => 'fct_order_lines'` で `dim_product_version_valid_from` ごとに `AGG`）まで。改定の前後への振り分けは SQL で足し合わせる
  - 改定の版は `start_node => 'dim_product_version'`（根でないノードも start_node にできる）で全版を出し、`list_price != previous_list_price` で絞る（明細のない版・商品も残る）
  - 明細は注文した時刻に有効だった版につながるので、「改定の版より前の版の明細 = 改定の前」になる。版は定価のほかにカテゴリでも切り替わるので、版ごとに足し合わせる必要がある
  - 価格の期間（同じ定価が続く版をまとめたもの）のディメンションを足せば1回の `GRAPH_EXPAND` に近づくが、T2 のためだけの形になるので見送った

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

## semantic model（MetricFlow）

指標の定義の正本（設計ノートの H6）。C1 の Graph と Measures は、ここから `scripts/gen_graph` で生成する。

- 書き方は Fusion の新しい書式。モデルの YAML（`models/marts/c1_star/_c1_star__models.yml`）に `semantic_model:` を書き、
  entity・dimension は列に、simple 指標はモデルの `metrics:` に置く。複数の semantic model にまたがる指標（ratio）はファイルの top-level の `metrics:`
- `dim_date` は MetricFlow の time spine を兼ねる（`time_spine.standard_granularity_column: date_day`）
- `dim_member` はフェーズ B（M10）で足した。`dim_product_scd2`（snapshot）には semantic model を置かず、`dim_product_version` に置いた（注文した時点のカテゴリは `fct_order_lines → dim_product_version` でたどる）

| semantic model | primary entity | foreign entity（→ Graph のエッジ） | simple 指標 |
|---|---|---|---|
| `fct_order_lines` | `order_line` | `sales_order` → `fct_orders`、`product` → `dim_product`、`product_version` → `dim_product_version` | `order_line_count`、`quantity_total`、`quantity_not_cancelled`、`line_amount_total`、`line_amount_not_cancelled` |
| `fct_orders` | `sales_order` | `session` → `fct_sessions`、`date_day`（`order_date`）→ `dim_date`、`person` → `dim_member` | `order_count`、`order_count_not_cancelled`、`merchandise_amount_total`、`total_amount_total` |
| `fct_returns` | `return` | `sales_order` → `fct_orders`、`product` → `dim_product` | `return_count`、`return_quantity_total`、`refund_amount_total` |
| `fct_sessions` | `session` | — | `session_count`、`purchase_session_count`、`page_view_total` |
| `fct_item_views` | `item_view` | `product` → `dim_product`、`session` → `fct_sessions` | `item_view_count`、`item_view_device_count` |
| `fct_category_device_activity` | `category_device` | — | `viewed_device_count`、`viewed_ordered_device_count`、`viewed_ordered_device_count_not_cancelled`、`viewed_ga4_purchased_device_count` |
| `dim_product` | `product` | — | `product_count` |
| `dim_product_version` | `product_version` | — | — |
| `dim_member` | `person` | — | `person_count` |
| `dim_date` | `date_day` | — | — |

ratio 指標（MetricFlow にだけある。Graph には生成されない）: `quantity_per_order_not_cancelled`、`line_amount_per_order_not_cancelled`、`viewed_ordered_device_rate_not_cancelled`

決めたこと

- 指標に `filter` を付けない。Measures の集計には WHERE が書けないので、gen_graph は filter 付きの指標を生成しない。
  行を絞る指標は `expr` の CASE で書く（例: `case when not is_cancelled then line_amount else 0 end`）。BigQuery の MEASURE でも MetricFlow でも通る
- 絞らない指標（`*_total`）と絞った指標（`*_not_cancelled`）を両方置く。どちらが「売上」かは用語集に置き、description には書かない
  - description は列の式（`is_cancelled = false の明細の line_amount の合計`）までにする（上の「description の書き方」）
- 名前の制約（`mf validate-configs` で見つけた）
  - dimension 名に `year`・`quarter`・`month` は使えない（MetricFlow の時間の粒度の予約語）。`calendar_year` などにした（Graph のプロパティも `year AS calendar_year`）
  - entity 名に `order` は使えない（MetricFlow が生成する SQL の `AS order` が BigQuery の予約語でエラーになる）。`sales_order` にした
  - Graph のプロパティ名は、ノードをまたいでも MEASURE と通常のプロパティで同じ名前にできない（BigQuery の `CREATE PROPERTY GRAPH` が `Property 'order_line_count' is defined as MEASURE, but there are other declarations with the same name` で失敗する）。
    `fct_category_device_activity` の明細の数の列を `order_line_count` にしたら、`fct_order_lines` の指標 `order_line_count` とぶつかったので `oms_order_line_count` にした。MEASURE が参照する列はプロパティになるので、列名と指標名はグラフ全体で重ならないようにする。通常のプロパティどうし（`category` など）は同じ名前でよい。gen_graph はこの衝突を生成前にエラーにする
- 時間の dimension の列（`order_date`）はそのまま entity にできない（1つの列には entity か dimension のどちらか）。`dim_date` へのキーは `derived_semantics.entities` で式として足した

### MetricFlow の検証（`mf validate-configs`）

Fusion は有償プラットフォームがないと semantic manifest の検証を飛ばす（`dbt parse` で dbt1005 の warning）。
`dbt-metricflow` を別の venv に入れて、Fusion が書いた `target/semantic_manifest.json` を検証する。

```sh
# 別の venv に入れる（このプロジェクトの依存にはしない）。dbt-core 1.12 が一緒に入る
uv venv ~/.venvs/mf --python 3.12
uv pip install --python ~/.venvs/mf/bin/python "dbt-metricflow[dbt-bigquery]"
#   dbt-core-experimental-parser のビルドが GitHub から wheel を落とす。証明書のエラーになったら SSL_CERT_FILE に certifi の cacert.pem を渡す

$DBT parse                                  # Fusion で target/semantic_manifest.json を書く
~/.venvs/mf/bin/mf validate-configs          # BigQuery にも小さなクエリを流す。--skip-dw で静的な検証だけ
~/.venvs/mf/bin/mf query --metrics quantity_per_order_not_cancelled,line_amount_per_order_not_cancelled
```

- dbt-metricflow 0.16.0（dbt-core 1.12.8、metricflow 0.214.0）で確認。`mf` は `target/semantic_manifest.json` を読むだけで、dbt Core で parse し直さない
  - dbt Core 1.12 の `dbt parse` は `require-dbt-version: >=2.0.0` で止まる。parse は Fusion に任せればよい
- 結果: 静的な検証、BigQuery に対する検証（semantic model・dimension・entity・measure・metric）とも ERRORS 0 / WARNINGS 0（K2・T1・T2 の semantic model を足したあとも同じ）
- `mf query` も Fusion の manifest で BigQuery に通る。K1（`line_amount_not_cancelled` を `metric_time__day` × `product__category`）は `truth.truth_k1` と 624 行すべて一致、G2 の ratio 2つも `truth.truth_g2` と一致した
  - K2: `--metrics viewed_device_count,viewed_ordered_device_count_not_cancelled,viewed_ordered_device_rate_not_cancelled --group-by category_device__category` は、閲覧のあるカテゴリ 45 行が `truth.truth_k2` とすべて一致（閲覧が 0 のカテゴリも 7 行出るので、閲覧が 0 の行は除いて比べた）
  - T1: `--metrics line_amount_not_cancelled --group-by product_version__category --start-time 2021-01-01 --end-time 2021-01-31` は `truth.truth_t1` と 37 行すべて一致

## C1 の Graph（`c1_graph`）

`models/marts/c1_star/graph/c1_graph.sql`（と C4 の `models/marts/c4_mart/graph/c4_graph.sql`）は `scripts/gen_graph` の生成物。semantic model を変えたら作り直してコミットする。

semantic manifest には C1 と C4 の semantic model が両方入っている。**`--include-semantic-models` で各グラフの10個を必ず指定する**
（指定しないと両方が1つの Graph に入ろうとして、ラベルの重複のエラーで止まる）。

```sh
cd dbt-gcp-enhance/dbt
$DBT parse                                   # target/semantic_manifest.json を更新

cd ../scripts/gen_graph
C1=dim_date,dim_product,dim_product_version,dim_member,fct_orders,fct_order_lines,fct_returns,fct_sessions,fct_item_views,fct_category_device_activity
C4=c4_dim_date,c4_dim_product,c4_dim_product_version,c4_dim_member,c4_fct_orders,c4_fct_order_lines,c4_fct_returns,c4_fct_sessions,c4_fct_item_views,c4_fct_category_device_activity

uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c1_graph --out ../../dbt/models/marts/c1_star/graph --include-semantic-models $C1
uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c4_graph --out ../../dbt/models/marts/c4_mart/graph --include-semantic-models $C4

# 生成物が最新か（違えば終了コード 1。書き込まない）
uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c1_graph --out ../../dbt/models/marts/c1_star/graph --include-semantic-models $C1 --check
uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c4_graph --out ../../dbt/models/marts/c4_mart/graph --include-semantic-models $C4 --check

cd ../../dbt
$DBT build -s c1_graph c4_graph              # Graph を作り直す（テーブルのデータは作らない）
```

- 既定では semantic model 名がそのままノードのラベルになるので、`GRAPH_EXPAND` の列名は `<semantic model 名>_<プロパティ>`（例: `fct_order_lines_order_date`、`dim_product_category`、`fct_orders_order_count_not_cancelled`）
- C4 は semantic model・指標の名前に `c4_` が付く（1つの dbt プロジェクトで名前は一意）。Graph の名前は上書きして C1 と同じにしている
  - semantic model の `config.meta.gen_graph.label` → ノードのラベル（エッジ名・`REFERENCES` もこのラベルを使う）
  - simple 指標の `config.meta.gen_graph.measure_name` → MEASURE 名
  - なので `c4_graph.sql` は `c1_graph.sql` と `ref()` の先だけが違い、`analyses/c4/` の列名・`start_node` も C1 と同じ（`models/marts/c4_mart/README.md`）
  - 上書きでラベル・MEASURE 名が重複したり、MEASURE 名が別のノードのプロパティ名とぶつかったりすると、gen_graph が生成前にエラーにする（`scripts/gen_graph/README.md`）

### 根と start_node

`GRAPH_EXPAND` は根（多対一の関係で入次数 0 のノード）から LEFT JOIN でたどる。根から届かない行は結果に出てこない。

```text
dim_product_version <─── fct_order_lines ───> fct_orders ───> dim_date
                                │                 ^    └────> fct_sessions
                                v                 │               ^
                           dim_product <─── fct_returns           │
                                ^                                 │
                                └──────────── fct_item_views ─────┘

fct_orders ───> dim_member（フェーズ B。上の図では省いた）
fct_category_device_activity（エッジなし）
```

- 根は `fct_order_lines`・`fct_returns`・`fct_item_views`・`fct_category_device_activity` の4つ。`start_node` を省くとエラーになる（`The graph has multiple root node tables (2), but no start_node was provided`。M4 の2根のとき）
  - 明細・注文・商品・日付・注文した時点の版の指標は `start_node => 'fct_order_lines'`、返品は `start_node => 'fct_returns'`
  - 閲覧は `start_node => 'fct_item_views'`、カテゴリ × 端末の閲覧と注文（K2）は `start_node => 'fct_category_device_activity'`
  - 版の一覧（明細のない版も含む。T2 の改定の版）は `start_node => 'dim_product_version'`
  - 返品と売上を一緒に出すときは、2つの `GRAPH_EXPAND` を共通のディメンション（カテゴリ・注文日など）で JOIN する
  - セッションだけを数えるときは `start_node => 'fct_sessions'`（注文から届くセッションは、購入のあったセッションだけ）
- `fct_returns → fct_order_lines` のエッジは張らない（`fct_returns.order_line_id` は dimension にした）
  - 張ると根が `fct_returns` だけになり、`start_node` なしの `GRAPH_EXPAND` がエラーにならずに「返品のある明細」だけを集計する。一時的な Graph で試すと、明細金額の合計が 313,822.7 ではなく 10,414.9 になった
  - 根を2つにして `start_node` を必須にし、黙って間違えないようにした
- 1つの根から同じノードに2通りでたどり着くエッジも張らない（例: `fct_order_lines → dim_date`、`fct_returns → dim_date`、`fct_sessions → dim_date`）
  - BigQuery は失敗しないが、そのノードの列がエッジごとに分かれ、`<エッジ名>_dim_date_<プロパティ>` という名前になる（一時的な Graph で確認）
  - 明細・返品・セッションの日付は、各ファクトの時間の dimension（`order_date`・`return_date`・`session_date`）として持つ

### BigQuery での確認（オンデマンド）

`dbt build -s c1_graph` で作り、`GRAPH_EXPAND` + `AGG` の結果を正解のテーブル（`truth`）と素の SQL に突き合わせた。

| 確かめたこと | 結果 |
|---|---|
| K1（`analyses/c1/k1_daily_category_sales_c1.sql`）vs `truth.truth_k1` | 624 行すべて一致（行の過不足 0、値の不一致 0、合計 161,671.1） |
| K1 の別解（`dim_date_year_month = '2020-12'`、`WHERE NOT fct_orders_is_cancelled` で絞って `line_amount_total`） | 624 行すべて一致 |
| K1 で絞らない指標（`line_amount_total`）を使った場合 | 27 行が不一致（合計 162,836.4）。罠は Graph でも残る |
| G2（`analyses/c1/g2_order_averages_c1.sql`）vs `truth.truth_g2` | 一致（注文 4,665、数量 20,528、金額 312,361.8、平均点数 4.4004、平均注文額 66.96）。WHERE で絞る版・素の SQL も同じ |
| カテゴリ別の注文数・数量・明細数 vs 素の SQL（`COUNT(DISTINCT order_id)` など） | 45 カテゴリすべて一致。注文数の合計 10,192 は注文の実数 4,681 より多い（複数カテゴリの注文を各カテゴリで1回ずつ数える。`COUNT(DISTINCT)` と同じ） |
| `start_node => 'fct_returns'` の返品数・返金額・届く注文 | 返品 396、返金額 9,605.5、届く注文 396（全 4,681 のうち返品のある注文だけ）。素の SQL と一致 |
| 返金額を元の注文日 × 現在のカテゴリで（`fct_returns → fct_orders`・`dim_product`） | 257 セルすべて素の SQL と一致 |
| `start_node => 'fct_orders'` | 注文 4,681。セッションのない注文 252 行も残る（LEFT JOIN）。届くセッション 4,013 |

K2・T1・T2 を足したあと（Graph を作り直して、K1・G2 も流し直した）。比べ方は、キーの列で正解と FULL OUTER JOIN し、片方にしかない行と、値の不一致（金額は 0.005、CVR は 1e-6 の許容）を数えた

| 問い | C0（`analyses/c0/`） | C1（`analyses/c1/`） |
|---|---|---|
| K1 vs `truth.truth_k1` | 624 行すべて一致（合計 161,671.1） | 624 行すべて一致（作り直したあとも同じ） |
| K2 vs `truth.truth_k2` | 45 行すべて一致（閲覧者の合計 268,010、購入者の合計 1,185） | 45 行すべて一致（`fct_category_device_activity` の Measures） |
| G2 vs `truth.truth_g2` | — | 一致（平均点数 4.4004、平均注文額 66.96。作り直したあとも同じ） |
| T1 vs `truth.truth_t1` | 37 行すべて一致（合計 56,621.3。`dim_product_version`） | 37 行すべて一致（`dim_product_version_category`） |
| T2 vs `truth.truth_t2` | 294 行すべて一致（改定日・前後の定価・前後の数量。数量の合計 2,246 / 2,620） | 294 行すべて一致（版ごとの `AGG` を SQL で前後に足し合わせる） |

罠は Graph でも残る（同じ Graph で確かめた）

- T1 を現在のカテゴリ（`dim_product_category`）で集計すると、37 行のうち 13 行が正解と合わない
- K2 の購入者を GA4 の purchase（`viewed_ga4_purchased_device_count`）で数えると 45 行のうち 19 行、キャンセルを含めて（`viewed_ordered_device_count`）数えると 5 行が合わない

- CASE 入りの MEASURE（`SUM(case when not is_cancelled then line_amount else 0 end)`、`COUNT(case when not is_cancelled then order_id end)`）は BigQuery で通り、正解と一致した
- `GRAPH_EXPAND` の結果に WHERE を書いて絞ってから `AGG` しても正しく集計される（G2・K1 の別解）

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
