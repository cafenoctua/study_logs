# C4（選択的 Vault）の公開層 `c4_mart`（フェーズ A）

cafenoctua/notes#128（M8）。C4 は Vault に会員の領域だけを入れる構成（設計ノートの H3）。
フェーズ A には会員の領域がないので、C4 の中身は C1 と同じになる。それでも C4 の Gemini エージェントは `c4_mart` だけを見るので、
`c4_mart` に自前のテーブルと Graph（`c4_graph`）を置く。会員の領域はフェーズ B（M9/M10）で Raw Vault から足す。

| ファイル | 中身 |
|---|---|
| `c4_<C1 のモデル名>.sql`（9つ） | C1 のスター（`c1_star`）のモデルを `ref` して `select *` するだけ |
| `_c4_mart__models.yml` | テーブル・列の description、contract、semantic model と指標（`c4_*`）、`c4_graph` の config |
| `graph/c4_graph.sql` | `scripts/gen_graph` で `c4_*` の semantic model だけから生成した Graph（手で編集しない） |
| `../../../analyses/c4/` | K1・K2・G2・T1・T2 を `c4_graph` で解く SQL（`analyses/c1/` と同じ形） |

`dbt_project.yml` は変えていない。データセット・タグ・contract などは `_c4_mart__models.yml` の `config:` に書いた。

## 使い回し方（決めたこと）

C1 のマートを、`c4_mart` の **テーブル** として写す（`select * from {{ ref('fct_orders') }}`、`materialized: table`）。

| 案 | 採否 | 理由 |
|---|---|---|
| A. `c4_mart` にテーブルとして写す（`ref` + `select *`） | 採用 | SQL の中身を複製しない（1モデル1行）。C4 のエージェントは `c4_mart` だけ読めればよい。lineage にも C1 → C4 が載る。データは小さいので写す費用は無視できる |
| B. `c4_mart` に view を置く | 不採用 | view を読むには元の `c1_star` の権限も要る（authorized view にするなら Terraform でデータセットの IAM を変える）。「C4 のエージェントは `c4_mart` だけを見る」が崩れる |
| C. C1 の SQL をマクロにして両方から呼ぶ | 不採用 | C1 のモデルを書き換えることになり、同じ計算を2回流す。フェーズ A では C4 の注文・商品は C1 と同じ行なので、写せば足りる |

- contract を enforced にした。C1 のモデルに列が増える・型が変わると、`select *` の結果と `_c4_mart__models.yml` の列がずれて build が失敗する。写しのずれはここで気づける
- テストは主キーの `unique` だけ。値の検査（`not_null`・`relationships`）は C1 のテストに任せる（中身は C1 と同じ行）
- description は C1 と同じ。C1 では別のテーブル名を指していた2か所だけ直した（`dim_product` の「版ごとの値」→ `dim_product_version`、`c1_star.dim_product_scd2`・`c1_star.stg_ga4_event_items` と書いて `c4_mart` にないことがわかるようにした）
- `dim_product_scd2`（snapshot）は写さない。C4 は C1 と同じく `dim_product_version` を使う
- フェーズ B で会員の領域を足すと、会員につながるモデル（`c4_fct_orders` など）は写しではなくなる。C1 と同じ列のままのモデルは写しのまま残す

## 名前の付け方

1つの dbt プロジェクトでは、モデル・semantic model・指標の名前が重複できない（MetricFlow も semantic model 名と指標名の一意を求める）。
なので C1 と同じものには `c4_` を付ける。BigQuery のテーブル名だけは C1 と同じにする。

| もの | C1 | C4 | 理由 |
|---|---|---|---|
| dbt のモデル名 | `fct_orders` | `c4_fct_orders` | dbt のモデル名はプロジェクトで一意 |
| BigQuery のテーブル（`alias`） | `c1_star.fct_orders` | `c4_mart.fct_orders` | エージェントが見る名前を C1 とそろえる（データセットで分かれる） |
| semantic model 名（= Graph のラベル） | `fct_orders` | `c4_fct_orders` | Fusion では既定でモデル名と同じ。semantic model 名は一意 |
| entity 名 | `sales_order`、`product` など | `c4_sales_order`、`c4_product` など | 同じ entity 名だと MetricFlow が C1 と C4 の semantic model を join できてしまう（`c4_fct_order_lines` から C1 の `dim_product` へ、など）。Graph には列名（expr）で出るので、名前の `c4_` は Graph に出てこない |
| dimension 名 | `category` など | 同じ | semantic model の中で閉じる（`c4_product__category` のように entity で区別される） |
| 指標名（= Graph の MEASURE 名） | `line_amount_not_cancelled` | `c4_line_amount_not_cancelled` | 指標名は一意 |
| Graph | `c1_star.c1_graph` | `c4_mart.c4_graph` | |

- `alias` が C1 と同じテーブル名なので、gen_graph が `ref()` するモデル名を semantic model の `config.meta.gen_graph.ref` で明示した（`node_relation.alias` のままだと `ref('fct_orders')` になり C1 を指す）
- time spine は C1 の `dim_date` だけ。`c4_dim_date` には付けない
- `GRAPH_EXPAND` の列名は `<ラベル>_<プロパティ>` なので、C4 では `c4_fct_order_lines_order_date`・`c4_dim_product_category`、指標は `c4_fct_order_lines_c4_line_amount_not_cancelled` のように `c4_` が2回出る
- `start_node` も `c4_` 付き（`start_node => 'c4_fct_order_lines'`）

## Graph の作り直し方

semantic manifest に C1 と C4 の semantic model が両方入ったので、**どちらの Graph も `--include-semantic-models` で対象を指定する**。
指定しないと、C1 と C4 の semantic model がすべて1つの Graph に入る（`c1_graph` の `--check` も失敗する）。

```sh
cd dbt-gcp-enhance/dbt
$DBT parse

cd ../scripts/gen_graph
C1=dim_date,dim_product,dim_product_version,fct_orders,fct_order_lines,fct_returns,fct_sessions,fct_item_views,fct_category_device_activity
C4=c4_dim_date,c4_dim_product,c4_dim_product_version,c4_fct_orders,c4_fct_order_lines,c4_fct_returns,c4_fct_sessions,c4_fct_item_views,c4_fct_category_device_activity

uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c4_graph --out ../../dbt/models/marts/c4_mart/graph --include-semantic-models $C4
uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c1_graph --out ../../dbt/models/marts/c1_star/graph --include-semantic-models $C1
# どちらも --check を付けると、生成物が最新か確かめる（違えば終了コード 1）

cd ../../dbt
$DBT build -s tag:c4_mart      # c4_mart のテーブルと c4_graph（C1 のテーブルは作り直さない）
```

- `c4_graph` は `c1_graph` から `c4_` を取り除くと1文字も違わない（ノード・エッジ・MEASURE・根が同じ）。根は `c4_fct_order_lines`・`c4_fct_returns`・`c4_fct_item_views`・`c4_fct_category_device_activity` の4つ
- 根と `start_node` の考え方は `dbt/README.md` の「C1 の Graph」と同じ

## BigQuery での確認（dbt Fusion 2.0.14・オンデマンド）

- `dbt build -s tag:c4_mart`: 9テーブル + `c4_graph` + テスト 9 がすべて成功（warning は C1 と同じ、主キーが NOT ENFORCED・NUMERIC の精度）
- `mf validate-configs`（dbt-metricflow 0.16.0）: 静的な検証、BigQuery に対する検証（semantic model・dimension・entity・measure・metric）とも ERRORS 0 / WARNINGS 0（C1 と C4 の両方）
  - `mf query --metrics c4_quantity_per_order_not_cancelled,c4_line_amount_per_order_not_cancelled` は 4.40043 / 66.9586（`truth.truth_g2` と同じ）
- `gen-graph --check`: `c1_graph`・`c4_graph` とも差分なし（上の `--include-semantic-models` 付き）
- `c4_graph` の DDL が参照するテーブルはすべて `c4_mart`（`c1_star` は出てこない）

`analyses/c4/` の結果を正解（`truth.truth_*`）とキーの列で FULL OUTER JOIN し、片方にしかない行と、値の不一致（金額は 0.005、CVR・平均点数は 1e-6 の許容）を数えた。

| 問い | 結果 |
|---|---|
| K1（`k1_daily_category_sales_c4.sql`）vs `truth.truth_k1` | 624 行すべて一致（過不足 0、値の不一致 0、合計 161,671.1） |
| K2（`k2_category_view_to_purchase_cvr_c4.sql`）vs `truth.truth_k2` | 45 行すべて一致（閲覧者の合計 268,010、購入者の合計 1,185、CVR の不一致 0） |
| G2（`g2_order_averages_c4.sql`）vs `truth.truth_g2` | 一致（平均点数 4.4004、平均注文額 66.96） |
| T1（`t1_category_sales_at_order_c4.sql`）vs `truth.truth_t1` | 37 行すべて一致（合計 56,621.3） |
| T2（`t2_quantity_around_price_change_c4.sql`）vs `truth.truth_t2` | 294 行すべて一致（前後の定価・数量。数量の合計 2,246 / 2,620） |

C1 の結果（`dbt/README.md`）と同じ値。

## 作る量の比較（C0〜C4）

`scripts/count_models/count_models.py` で数える（標準ライブラリだけ。先に `dbt parse` して `target/semantic_manifest.json` を作る）。
どのファイルがどの構成のものかは `scripts/count_models/count_models.toml` に書く。C2・C3 は作ったときにそこへ足す。

```sh
cd dbt-gcp-enhance
python3 scripts/count_models/count_models.py          # Markdown の表（--json で JSON）
```

2026-12-09 の main + この PR の時点:

| 構成 | モデル | SQL 行 | YAML 行（うち semantic） | semantic model | 指標（simple / ratio など） | Graph（ファイル / 行） | 問いの SQL（ファイル / 行） |
|---|---:|---:|---:|---:|---:|---:|---:|
| 共有 | 9 | 209 | 360（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C0 | 10 | 194 | 553（0） | 0 | 0 / 0 | 0 / 0 | 4 / 70 |
| C1 | 10 | 194 | 868（315） | 9 | 22 / 3 | 1 / 175 | 5 / 66 |
| C4 | 9 | 9 | 815（349） | 9 | 22 / 3 | 1 / 175 | 5 / 66 |
| C4（C0 を含む） | 19 | 203 | 1368（349） | 9 | 22 / 3 | 1 / 175 | — |

- 共有: staging（`models/staging/`。フェーズ B の CRM は除く）。どの構成の数にも入れない
- C0: `c1_star` のスター（`dim_member` はフェーズ B なので除く）+ snapshot。YAML は `_c1_star__models.yml` から semantic model まわりの行を除いた数
- C1: C0 と同じファイル + semantic model の行 + `c1_graph`
- C4: `c4_mart` のファイルだけ。C4 は C0 のスター（`c1_star`）の上に載るので、「C0 を含む」の行に足した数を出した（C1 の semantic model の行は含めない）
- 数え方: 行数は空行とコメントだけの行を除く。モデル数は `.sql` のモデル（Graph を除く）と snapshot。Graph は `materialized='property_graph'` のファイル。
  semantic まわりの YAML の行は `semantic_model`・`agg_time_dimension`・`derived_semantics`・`time_spine`・`entity`・`dimension`・`granularity`・`metrics` のブロック。
  semantic model は semantic manifest の `node_relation` のデータセットで、指標は参照する semantic model で構成に割り当てる

読み方

- フェーズ A の C4 が新たに書く SQL は 9 行（写すだけ）。書く量のほとんどは YAML（列の description と contract が 466 行、semantic model が 349 行）
- C1 の semantic model（315 行）より C4 の方が 34 行多いのは、`config.meta.gen_graph.ref`（alias を C1 と同じにしたため）の分
- Graph は生成物なので、手で書く量には入らない（175 行）

## 未解決・あとでやること

- `dbt/README.md` の「C1 の Graph」の作り直しの手順は `--include-semantic-models` なしのまま。この PR のあとは C1 の9つを指定しないと `c4_*` も入る。README を直す（別の PR。並行の M5 との衝突を避けてこの PR では触っていない）
- `c4_` の付いたラベル・MEASURE 名（`c4_fct_order_lines_c4_line_amount_not_cancelled`）が、C1 と C4 の Gemini の比較にどれだけ効くかはわからない。
  外すなら、gen_graph にラベル・MEASURE 名を上書きする meta（例: `meta.gen_graph.label`）を足すか、C4 を別の dbt プロジェクトに分ける
- C1 の YAML（description・semantic model）を変えたら、C4 の YAML も手で合わせる。列のずれは contract で気づけるが、description と指標の式のずれは気づけない
- `c4_graph` の description は dbt の docs にだけ残る（`property_graph` materialization は persist_docs をしない。`c1_graph` も同じ）
