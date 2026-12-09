# C3（Raw Vault → Information Mart）の公開層 `c3_mart`（フェーズ A）

cafenoctua/notes#127（M7）。C3 は、すべての領域を Raw Vault（`raw_vault`。`models/raw_vault/README.md`）に通し、その上に C1 と同じ形の Information Mart を組む構成。
C3 の Gemini エージェントは `c3_mart` だけを見るので、`c3_mart` に C1 のスター（`c1_star`）と同じテーブル名・列のテーブルと、Graph（`c3_graph`）を置く。

| ファイル | 中身 |
|---|---|
| `c3_<C1 のモデル名>.sql`（9つ） | `raw_vault` の Hub・Link・Satellite から C1 のモデルと同じ列を組む SQL |
| `_c3_mart__models.yml` | テーブル・列の description、contract、テスト（C1 と同じもの）、semantic model と指標（`c3_*`）、`c3_graph` の config |
| `graph/c3_graph.sql` | `scripts/gen_graph` で `c3_*` の semantic model だけから生成した Graph（手で編集しない）。ラベル・MEASURE 名は `c1_graph` と同じ |
| `../../../analyses/c3/` | K1・K2・G2・T1・T2 を `c3_graph` で解く SQL（`analyses/c1/` とはグラフ名だけが違う） |

`dbt_project.yml` は変えていない。データセット・タグ・contract などは `_c3_mart__models.yml` の `config:` に書いた（C4 と同じ）。

```sh
cd dbt-gcp-enhance/dbt
$DBT build -s tag:raw_vault   # Raw Vault（先に要る）
$DBT build -s tag:c3_mart     # c3_mart のテーブル 9 + c3_graph + テスト 39
```

## 何を読むか（決めたこと）

- `c3_mart` のモデルが読むのは `raw_vault` と、`c3_mart` の別のモデルだけ。`c1_star`（staging・スター・snapshot）は読まない
  - C1 のモデルが別のモデルを読むところ（`fct_order_lines` → `dim_product_version`、`fct_category_device_activity` → `fct_item_views` など）は、C3 でも `c3_` のモデルを読む
  - `c3_dim_date` は C1 の `dim_date` と同じ式（どのテーブルも読まない日付の列）
- staging で作っていた列（業務の規則）は Mart で作る。式は staging と同じ
  - `order_line_id`（`order_id-line_number`）、`is_cancelled`（`order_status = 'cancelled'`）、`return_date`（`returned_at` の America/Los_Angeles の日付）
  - `product_version_key`（`product_id|valid_from の America/Los_Angeles の日付`）、`session_key`（`user_pseudo_id-ga_session_id`）、`event_item_key`（`event_key-item_index`）
- Satellite は今は1キー1行だが、どれも「キーごとに ldts が最大の行」に絞ってから使う（内容が変わった行が届いても壊れないように）

| C3 のモデル | 読むもの | 組み方 |
|---|---|---|
| `c3_dim_date` | なし | C1 の `dim_date` と同じ |
| `c3_dim_product` | `hub_product`・`sat_product_state` | 商品ごとに ldts が最大の行 |
| `c3_dim_product_version` | `hub_product`・`sat_product` | 版（`hk_product_h` × `valid_from`）ごとに ldts が最大の行（あとから届いた訂正が勝つ）。`recorded_at` は ldts。`previous_list_price` は C1 と同じ `lag` |
| `c3_fct_orders` | `hub_order`・`sat_order`・`link_order_device`・`hub_device`・`link_order_product`・`sat_order_line`・`link_order_session`・`hub_session` | 明細の数・数量を足す。`session_key` は `link_order_session` で ldts が最も早い組のセッション、`is_measured_in_ga4` はその組があるか |
| `c3_fct_order_lines` | `link_order_product`・`sat_order_line`・`hub_order`・`hub_product`、`c3_fct_orders`・`c3_dim_product_version` | 注文の端末・時刻・キャンセルは `c3_fct_orders`、版は `valid_from <= ordered_at < valid_to` |
| `c3_fct_returns` | `nh_link_return`・`hub_order`・`hub_product`、`c3_fct_orders` | 端末は `c3_fct_orders` |
| `c3_fct_sessions` | `nh_link_ga4_event`・`hub_session` | イベントをセッションごとに集計。端末の種類などは最初のイベントの NULL でない値（staging と同じ規則） |
| `c3_fct_item_views` | `nh_link_ga4_event_item`・`nh_link_ga4_event`・`hub_device`・`hub_session`・`hub_product` | イベント名が `view_item` の items。`item_id` が無効値の要素は unknown key で `hub_product` に当たらず `product_id` が NULL（C1 と同じ） |
| `c3_fct_category_device_activity` | `c3_fct_item_views`・`c3_dim_product`・`c3_fct_order_lines`、GA4 の purchase の items（`nh_link_ga4_event_item`・`nh_link_ga4_event`・`hub_device`・`hub_product`） | C1 と同じ集計 |

- 組み方は `models/raw_vault/README.md` の「C3（Information Mart）」で `c1_star` と突き合わせた SQL をもとにした
- `fct_orders.session_key`: C1 は GA4 の purchase のイベントのうち最初のもののセッション、C3 は `link_order_session`（transaction_id があるイベントすべて）で ldts が最も早い組のセッション。このデータでは transaction_id があるのは purchase だけなので同じ値になる（下の突き合わせで 0 / 0）
- `dim_product_scd2`（snapshot）に当たるモデルは作らない。C1 の semantic model・Graph が使うのは `dim_product_version` だけ。訂正の前の内容は `raw_vault.sat_product` に残っている
- テストは C1 と同じもの（`unique`・`not_null`・`relationships`。`relationships` の先は `c3_` のモデル）。C4（写し）と違い、中身を自前で組むので値の検査も C3 で持つ

## 名前の付け方

C4（`models/marts/c4_mart/README.md`、PR #74・#76）と同じ決め方。1つの dbt プロジェクトで名前が重複できないものに `c3_` を付け、BigQuery のテーブル名と Graph の中の名前は C1 と同じにする。

| もの | C1 | C3 |
|---|---|---|
| dbt のモデル名 | `fct_orders` | `c3_fct_orders` |
| BigQuery のテーブル（`alias`） | `c1_star.fct_orders` | `c3_mart.fct_orders` |
| semantic model 名 | `fct_orders` | `c3_fct_orders` |
| entity 名 | `sales_order`、`product` など | `c3_sales_order`、`c3_product` など（C1 の semantic model と join できないように） |
| 指標名 | `line_amount_not_cancelled` | `c3_line_amount_not_cancelled` |
| Graph のラベル | `fct_orders` | `fct_orders`（semantic model の `config.meta.gen_graph.label`） |
| Graph の MEASURE 名 | `line_amount_not_cancelled` | `line_amount_not_cancelled`（simple 指標の `config.meta.gen_graph.measure_name`） |
| gen_graph が `ref` するモデル | `fct_orders` | `c3_fct_orders`（semantic model の `config.meta.gen_graph.ref`。alias が C1 と同じなので明示する） |
| Graph | `c1_star.c1_graph` | `c3_mart.c3_graph` |

- time spine は C1 の `dim_date` だけ。`c3_dim_date` には付けない
- `_c3_mart__models.yml` の description・semantic model・指標の式は C1 と同じ（C4 の YAML の `c4_` を `c3_` にし、C1 のテストを足した）。
  description を変えたのは、C1 では `c1_star` の別のテーブルを指していた2か所（`dim_product_version` の表の description と、`ga4_purchase_item_count`）だけ。どちらも Graph のプロパティの description には出ない

## Graph の作り直し方

ラベル・MEASURE 名の上書き（`label`・`measure_name`）は PR #76（`feat/dbt-gcp-c4-graph-names`）の gen_graph にしかない。
このブランチの gen_graph（main と同じ）で生成すると、ラベルと MEASURE 名に `c3_` が付き、`--check` も差分ありで終了コード 1 になる。#76 がマージされるまでは #76 のブランチの gen_graph で生成する。

```sh
cd dbt-gcp-enhance/dbt
$DBT parse

cd ../scripts/gen_graph   # #76 のマージ後。それまでは #76 のブランチの scripts/gen_graph で --manifest にこのブランチのパスを渡す
C3=c3_dim_date,c3_dim_product,c3_dim_product_version,c3_fct_orders,c3_fct_order_lines,c3_fct_returns,c3_fct_sessions,c3_fct_item_views,c3_fct_category_device_activity
uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c3_graph --out ../../dbt/models/marts/c3_mart/graph --include-semantic-models $C3
# --check を付けると、生成物が最新か確かめる
```

- `c3_graph.sql` は `c1_graph.sql` と `ref()` の先（`ref('fct_orders')` / `ref('c3_fct_orders')`）だけが違う（18 か所。ラベル・プロパティ・description・MEASURE・エッジ名は同じ）。
  `diff <(sed "s/ref('c3_/ref('/" c3_mart/graph/c3_graph.sql) c1_star/graph/c1_graph.sql` で差分なし
- 根と `start_node` は C1 と同じ（`dbt/README.md` の「C1 の Graph」）

## BigQuery での確認（dbt Fusion 2.0.14・オンデマンド・2026-12-09）

- `dbt build -s tag:c3_mart`: 9テーブル + `c3_graph` + テスト 39 がすべて成功（warning は C1 と同じ、主キーが NOT ENFORCED・NUMERIC の精度）
- `c3_graph` の DDL が参照するテーブルはすべて `c3_mart`。manifest の依存も `raw_vault` と `c3_mart` だけ（`c1_star` はない）
- `mf validate-configs`（dbt-metricflow 0.16.0）: 静的な検証、BigQuery に対する検証（semantic model・dimension・entity・measure・metric）とも ERRORS 0 / WARNINGS 0（C1 と C3 の両方）
  - `mf query --metrics c3_quantity_per_order_not_cancelled,c3_line_amount_per_order_not_cancelled` は 4.40043 / 66.9586（`truth.truth_g2` と同じ）
- `gen-graph --check`（#76 のブランチの gen_graph）: `c3_graph`・`c1_graph` とも差分なし

`c3_mart` の各テーブルと `c1_star` の同じ名前のテーブルを `EXCEPT DISTINCT` で両方向に比べた（全列）

| テーブル | 行数（C3 / C1） | C3 にだけある行 | C1 にだけある行 |
|---|---:|---:|---:|
| `dim_date` | 731 / 731 | 0 | 0 |
| `dim_product` | 1,393 / 1,393 | 0 | 0 |
| `dim_product_version` | 1,759 / 1,759 | 0 | 0 |
| `fct_orders` | 4,681 / 4,681 | 0 | 0 |
| `fct_order_lines` | 13,908 / 13,908 | 0 | 0 |
| `fct_returns` | 396 / 396 | 0 | 0 |
| `fct_sessions` | 360,129 / 360,129 | 0 | 0 |
| `fct_item_views` | 2,748,246 / 2,748,246 | 0 | 0 |
| `fct_category_device_activity` | 276,430 / 276,430 | 0 | 0 |

`analyses/c3/` の結果を正解（`truth.truth_*`）とキーの列で FULL OUTER JOIN し、片方にしかない行と、値の不一致（金額は 0.005、CVR・平均は 1e-6 の許容）を数えた。
キーは NULL も等しいとみなして結合し（キーが NULL の行は 0）、片方にしかない行は各側に足した印の列で数えた。G2 は分析の SQL が丸めているので、正解も同じ桁に丸めて比べた。

| 問い | 結果 |
|---|---|
| K1（`k1_daily_category_sales_c3.sql`）vs `truth.truth_k1` | 624 行すべて一致（過不足 0、値の不一致 0、合計 161,671.1） |
| K2（`k2_category_view_to_purchase_cvr_c3.sql`）vs `truth.truth_k2` | 45 行すべて一致（閲覧者の合計 268,010、購入者の合計 1,185、CVR の不一致 0） |
| G2（`g2_order_averages_c3.sql`）vs `truth.truth_g2` | 一致（平均点数 4.4004、平均注文額 66.96） |
| T1（`t1_category_sales_at_order_c3.sql`）vs `truth.truth_t1` | 37 行すべて一致（合計 56,621.3） |
| T2（`t2_quantity_around_price_change_c3.sql`）vs `truth.truth_t2` | 294 行すべて一致（前後の定価・数量。数量の合計 2,246 / 2,620） |

C1 の結果（`dbt/README.md`）と同じ値（K1 は C1 と同じ）。

## 作る量（C0・C1・C3）

PR #74 の `scripts/count_models/count_models.py` で数えた（このブランチにはまだない）。
`count_models.toml` に次の2つを足した設定で、このブランチの `dbt parse` のあとに数えた（#74 のマージ後に `count_models.toml` へ足す）。

```toml
[[configurations]]
name = "Raw Vault"
description = "C2・C3 で共有する Raw Vault（raw_vault。stage を含む）"
models = ["models/raw_vault/**/*.sql"]
yaml = ["models/raw_vault/**/*.yml"]
yaml_semantic = "include"
semantic_datasets = []

[[configurations]]
name = "C3"
description = "Raw Vault → Information Mart（c3_mart）+ semantic model + 生成した Graph（c3_graph）"
models = ["models/marts/c3_mart/*.sql", "models/marts/c3_mart/graph/*.sql"]
yaml = ["models/marts/c3_mart/*.yml"]
yaml_semantic = "include"
analyses = ["analyses/c3/*.sql"]
semantic_datasets = ["c3_mart"]
depends_on = ["Raw Vault"]
```

| 構成 | モデル | SQL 行 | YAML 行（うち semantic） | semantic model | 指標（simple / ratio など） | Graph（ファイル / 行） | 問いの SQL（ファイル / 行） |
|---|---:|---:|---:|---:|---:|---:|---:|
| 共有 | 9 | 209 | 360（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C0 | 10 | 194 | 553（0） | 0 | 0 / 0 | 0 / 0 | 4 / 70 |
| C1 | 10 | 194 | 868（315） | 9 | 22 / 3 | 1 / 175 | 5 / 66 |
| Raw Vault | 28 | 437 | 738（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C3（Information Mart） | 9 | 263 | 1000（446） | 9 | 22 / 3 | 1 / 175 | 5 / 66 |
| C3（Raw Vault を含む） | 37 | 700 | 1738（446） | 9 | 22 / 3 | 1 / 175 | — |

- 共有: staging（`models/staging/`。フェーズ B の CRM は除く）。どの構成の数にも入れない
- Raw Vault: Hub 4・Link 4・non-historized link 3・Satellite 4 と stage 13（`models/raw_vault/`）。C2 と共有するが、C3 の数には全部入る
- 数え方は C4 の README と同じ（行数は空行とコメントだけの行を除く。Graph は生成物で手で書く量には入らない）

読み方

- C3 の Mart の SQL（263 行）は C1 のスター（194 行。snapshot を含む）より 69 行多い。Satellite を「キーごとに ldts が最大の行」に絞る式、Hub を join してビジネスキーに戻す式、staging でしていた式（`order_line_id`・`session_key` など）を Mart で書くため
- C3 全体（Raw Vault を含む）は C1 の 3.6 倍の SQL 行（700 / 194）、2 倍の YAML 行（1,738 / 868）。モデルの数は 3.7 倍（37 / 10）
- semantic model の行（446）は C4 と同じ。C1（315）との差は `config.meta.gen_graph` の `ref`・`label`・`measure_name`
- YAML の 1,000 行は C4（912 行）より 88 行多い。C1 と同じテストを持つため

## 未解決・あとでやること

- `gen-graph --check` で `c3_graph` が最新と確かめるには #76（ラベル・MEASURE 名の上書き）のマージが要る。このブランチの gen_graph では差分ありになる
- `count_models.toml`（#74）に Raw Vault と C3 を足す（上の設定）
- C1 の YAML（description・semantic model・テスト）を変えたら、C3 の YAML も手で合わせる。列のずれは contract で気づけるが、description と指標の式のずれは気づけない（`c3_graph.sql` と `c1_graph.sql` の diff で気づける）
- MetricFlow の名前（semantic model・entity・指標）は `c3_` 付き。C3 のエージェントに `mf query` を使わせるなら、そこの名前は C1 と違う
- フェーズ B（cafenoctua/notes#129）で会員の Hub・Satellite・Link が Raw Vault に入ったら、`dim_member` と会員につながる列を `c3_mart` に足す
- `c3_graph` の description は dbt の docs にだけ残る（`property_graph` materialization は persist_docs をしない。`c1_graph` も同じ）
