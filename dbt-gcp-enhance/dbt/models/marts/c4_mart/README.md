# C4（選択的 Vault）の公開層 `c4_mart`（フェーズ A・B）

cafenoctua/notes#128（M8）、フェーズ B の会員は cafenoctua/notes#130（M10）。C4 は Vault に会員の領域だけを入れる構成（設計ノートの H3）。
フェーズ A には会員の領域がないので、C4 の中身は C1 と同じになる。それでも C4 の Gemini エージェントは `c4_mart` だけを見るので、
`c4_mart` に自前のテーブルと Graph（`c4_graph`）を置く。会員の領域はフェーズ B（M10）で Raw Vault（M9 で C3 と共有）から足した（下の「フェーズ B」）。

| ファイル | 中身 |
|---|---|
| `c4_<C1 のモデル名>.sql`（10） | C1 のスター（`c1_star`）のモデルを `ref` して `select *` するだけ。フェーズ B の `c4_dim_member` は Raw Vault から組み、`c4_fct_orders`・`c4_fct_order_lines`・`c4_fct_returns`・`c4_fct_sessions` は C1 の行を写して `person_key` だけを Raw Vault から付け直す |
| `_c4_mart__models.yml` | テーブル・列の description、contract、semantic model と指標（`c4_*`）、`c4_graph` の config |
| `graph/c4_graph.sql` | `scripts/gen_graph` で `c4_*` の semantic model だけから生成した Graph（手で編集しない）。ラベル・MEASURE 名は `c1_graph` と同じ |
| `../../../analyses/c4/` | K1・K2・G2・T1・T2 を `c4_graph` で解く SQL（`analyses/c1/` とはグラフ名だけが違う）。フェーズ B の G1・R1・R2 |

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
- フェーズ B で会員の領域を足すと、会員につながるモデル（`c4_fct_orders` など）は写しではなくなる。C1 と同じ列のままのモデルは写しのまま残す（M10 でそうした。下の「フェーズ B」）

## 名前の付け方

1つの dbt プロジェクトでは、モデル・semantic model・指標の名前が重複できない（MetricFlow も semantic model 名と指標名の一意を求める）。
なので C1 と同じものには `c4_` を付ける。BigQuery のテーブル名と、Graph の中の名前（ラベル・MEASURE 名）は C1 と同じにする。

| もの | C1 | C4 | 理由 |
|---|---|---|---|
| dbt のモデル名 | `fct_orders` | `c4_fct_orders` | dbt のモデル名はプロジェクトで一意 |
| BigQuery のテーブル（`alias`） | `c1_star.fct_orders` | `c4_mart.fct_orders` | エージェントが見る名前を C1 とそろえる（データセットで分かれる） |
| semantic model 名 | `fct_orders` | `c4_fct_orders` | Fusion では既定でモデル名と同じ。semantic model 名は一意 |
| Graph のラベル（ノードのエイリアス） | `fct_orders` | `fct_orders` | semantic model の `config.meta.gen_graph.label` で C1 と同じにする |
| entity 名 | `sales_order`、`product` など | `c4_sales_order`、`c4_product` など | 同じ entity 名だと MetricFlow が C1 と C4 の semantic model を join できてしまう（`c4_fct_order_lines` から C1 の `dim_product` へ、など）。Graph には列名（expr）で出るので、名前の `c4_` は Graph に出てこない |
| dimension 名 | `category` など | 同じ | semantic model の中で閉じる（`c4_product__category` のように entity で区別される） |
| 指標名 | `line_amount_not_cancelled` | `c4_line_amount_not_cancelled` | 指標名は一意 |
| Graph の MEASURE 名 | `line_amount_not_cancelled` | `line_amount_not_cancelled` | simple 指標の `config.meta.gen_graph.measure_name` で C1 と同じにする |
| Graph | `c1_star.c1_graph` | `c4_mart.c4_graph` | |

- `alias` が C1 と同じテーブル名なので、gen_graph が `ref()` するモデル名を semantic model の `config.meta.gen_graph.ref` で明示した（`node_relation.alias` のままだと `ref('fct_orders')` になり C1 を指す）
- time spine は C1 の `dim_date` だけ。`c4_dim_date` には付けない
- Graph の名前を C1 とそろえたのは、C1 と C4 の Gemini の比較で、名前の違い（`c4_` の有無）が結果に効かないようにするため
  - `GRAPH_EXPAND` の列名（`<ラベル>_<プロパティ>`）は C1 と同じ: `fct_order_lines_order_date`・`dim_product_category`・`fct_order_lines_line_amount_not_cancelled`
  - エッジ名（`fct_order_lines_to_fct_orders` など）と `start_node`（`start_node => 'fct_order_lines'`）も C1 と同じ
  - C1 と C4 の Graph で違うのは、グラフ名（`c1_star.c1_graph` / `c4_mart.c4_graph`）と、ノード・エッジが指すテーブル（`ref()` の先）だけ
- 上書きの仕組みは `scripts/gen_graph/README.md` の「ラベルと MEASURE 名の上書き」。上書きした名前が重複したり、MEASURE 名が別のノードのプロパティ名とぶつかったりすると、gen_graph が生成前にエラーにする

## Graph の作り直し方

semantic manifest に C1 と C4 の semantic model が両方入ったので、**どちらの Graph も `--include-semantic-models` で対象を指定する**。
指定しないと、C1 と C4 の semantic model が1つの Graph に入ろうとして、ラベルが重複するエラー（`ノードのラベルが重複する: 'dim_date'`）で止まる。

```sh
cd dbt-gcp-enhance/dbt
$DBT parse

cd ../scripts/gen_graph
C1=dim_date,dim_product,dim_product_version,dim_member,fct_orders,fct_order_lines,fct_returns,fct_sessions,fct_item_views,fct_category_device_activity
C4=c4_dim_date,c4_dim_product,c4_dim_product_version,c4_dim_member,c4_fct_orders,c4_fct_order_lines,c4_fct_returns,c4_fct_sessions,c4_fct_item_views,c4_fct_category_device_activity

uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c4_graph --out ../../dbt/models/marts/c4_mart/graph --include-semantic-models $C4
uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c1_graph --out ../../dbt/models/marts/c1_star/graph --include-semantic-models $C1
# どちらも --check を付けると、生成物が最新か確かめる（違えば終了コード 1）

cd ../../dbt
$DBT build -s tag:c4_mart      # c4_mart のテーブルと c4_graph（C1 のテーブルは作り直さない）
```

- `c4_graph.sql` は `c1_graph.sql` と `ref()` の先（`ref('fct_orders')` / `ref('c4_fct_orders')`）だけが違う（フェーズ A はノード 9・エッジ 9 の 18 行、フェーズ B はノード 10・エッジ 10 の 20 行。ラベル・プロパティ・MEASURE・エッジ名は同じ）。
  `diff <(sed "s/ref('c4_/ref('/" c4_mart/graph/c4_graph.sql) c1_star/graph/c1_graph.sql` で差分なし
- 根は C1 と同じ `fct_order_lines`・`fct_returns`・`fct_item_views`・`fct_category_device_activity` の4つ
- 根と `start_node` の考え方は `dbt/README.md` の「C1 の Graph」と同じ

## BigQuery での確認（dbt Fusion 2.0.14・オンデマンド）

- `dbt build -s tag:c4_mart`: 9テーブル + `c4_graph` + テスト 9 がすべて成功（warning は C1 と同じ、主キーが NOT ENFORCED・NUMERIC の精度）
- ラベル・MEASURE 名を C1 にそろえたあと: `dbt build -s c4_graph c1_graph` が成功。`mf validate-configs` も ERRORS 0 / WARNINGS 0（指標の `config.meta` は MetricFlow の検証を通る）
- `mf validate-configs`（dbt-metricflow 0.16.0）: 静的な検証、BigQuery に対する検証（semantic model・dimension・entity・measure・metric）とも ERRORS 0 / WARNINGS 0（C1 と C4 の両方）
  - `mf query --metrics c4_quantity_per_order_not_cancelled,c4_line_amount_per_order_not_cancelled` は 4.40043 / 66.9586（`truth.truth_g2` と同じ）
- `gen-graph --check`: `c1_graph`・`c4_graph` とも差分なし（上の `--include-semantic-models` 付き）
- `c4_graph` の DDL が参照するテーブルはすべて `c4_mart`（`c1_star` は出てこない）

`analyses/c4/` の結果を正解（`truth.truth_*`）とキーの列で FULL OUTER JOIN し、片方にしかない行と、値の不一致（金額は 0.005、CVR・平均点数は 1e-6 の許容）を数えた。
キーは NULL も等しいとみなして結合し（キーが NULL の行は 0）、片方にしかない行は各側に足した印の列で数えた。名前をそろえたあとの Graph で流し直しても同じ結果。

| 問い | 結果 |
|---|---|
| K1（`k1_daily_category_sales_c4.sql`）vs `truth.truth_k1` | 624 行すべて一致（過不足 0、値の不一致 0、合計 161,671.1） |
| K2（`k2_category_view_to_purchase_cvr_c4.sql`）vs `truth.truth_k2` | 45 行すべて一致（閲覧者の合計 268,010、購入者の合計 1,185、CVR の不一致 0） |
| G2（`g2_order_averages_c4.sql`）vs `truth.truth_g2` | 一致（平均点数 4.4004、平均注文額 66.96） |
| T1（`t1_category_sales_at_order_c4.sql`）vs `truth.truth_t1` | 37 行すべて一致（合計 56,621.3） |
| T2（`t2_quantity_around_price_change_c4.sql`）vs `truth.truth_t2` | 294 行すべて一致（前後の定価・数量。数量の合計 2,246 / 2,620） |

C1 の結果（`dbt/README.md`）と同じ値。

## 作る量の比較（C0〜C4。フェーズ A の時点）

`scripts/count_models/count_models.py` で数える（標準ライブラリだけ。先に `dbt parse` して `target/semantic_manifest.json` を作る）。
どのファイルがどの構成のものかは `scripts/count_models/count_models.toml` に書く。C2・C3 は作ったときにそこへ足す。

```sh
cd dbt-gcp-enhance
python3 scripts/count_models/count_models.py          # Markdown の表（--json で JSON）
```

2026-12-09 の main + この PR（ラベル・MEASURE 名の上書きを足したあと）の時点:

| 構成 | モデル | SQL 行 | YAML 行（うち semantic） | semantic model | 指標（simple / ratio など） | Graph（ファイル / 行） | 問いの SQL（ファイル / 行） |
|---|---:|---:|---:|---:|---:|---:|---:|
| 共有 | 9 | 209 | 360（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C0 | 10 | 194 | 553（0） | 0 | 0 / 0 | 0 / 0 | 4 / 70 |
| C1 | 10 | 194 | 868（315） | 9 | 22 / 3 | 1 / 175 | 5 / 66 |
| C4 | 9 | 9 | 912（446） | 9 | 22 / 3 | 1 / 175 | 5 / 66 |
| C4（C0 を含む） | 19 | 203 | 1465（446） | 9 | 22 / 3 | 1 / 175 | — |

- 共有: staging（`models/staging/`。フェーズ B の CRM は除く）。どの構成の数にも入れない
- C0: `c1_star` のスター（`dim_member` はフェーズ B なので除く）+ snapshot。YAML は `_c1_star__models.yml` から semantic model まわりの行を除いた数
- C1: C0 と同じファイル + semantic model の行 + `c1_graph`
- C4: `c4_mart` のファイルだけ。C4 は C0 のスター（`c1_star`）の上に載るので、「C0 を含む」の行に足した数を出した（C1 の semantic model の行は含めない）
- 数え方: 行数は空行とコメントだけの行を除く。モデル数は `.sql` のモデル（Graph を除く）と snapshot。Graph は `materialized='property_graph'` のファイル。
  semantic まわりの YAML の行は `semantic_model`・`agg_time_dimension`・`derived_semantics`・`time_spine`・`entity`・`dimension`・`granularity`・`metrics` のブロック。
  semantic model は semantic manifest の `node_relation` のデータセットで、指標は参照する semantic model で構成に割り当てる

読み方

- フェーズ A の C4 が新たに書く SQL は 9 行（写すだけ）。書く量のほとんどは YAML（列の description と contract が 466 行、semantic model が 446 行）
- C1 の semantic model（315 行）より C4 の方が 131 行多い。34 行は `config.meta.gen_graph.ref`（alias を C1 と同じにしたため）、
  97 行は Graph の名前を C1 にそろえる上書き（`label` 9 行、指標ごとの `measure_name` 4 行 × 22）
- Graph は生成物なので、手で書く量には入らない（175 行）

## フェーズ B: 会員を足す（M10、cafenoctua/notes#130）

フェーズ B では CRM（会員）が届く。C4 では、これが「会員の領域が Vault に昇格する」出来事になる。
C1（C0 と共有する `c1_star`）にも同じ会員を足し、C0・C1・C3・C4 の公開層を同じ形にそろえた（形は `models/marts/c3_mart/README.md` の「フェーズ B: 会員（M9）と、C1 が合わせる形」）。

### C0/C1（`c1_star`）: staging から直接組む

| モデル | 変更 | 読むもの |
|---|---|---|
| `dim_member` | 新規（M9 までは無効の仮置き） | `stg_crm_members`・`stg_crm_member_devices` |
| `fct_orders` | `person_key` を足す（`user_pseudo_id` の次） | 上の2つに加えて、今までどおり OMS・GA4 の staging |
| `fct_sessions` | `person_key` を足す（`user_pseudo_id` の次） | 同上 |
| `fct_order_lines`・`fct_returns` | `person_key` を足す | `fct_orders` から引く（C3 と同じ。`fct_returns` は注文の端末も `stg_oms_orders` ではなく `fct_orders` から引くようにした） |

- 人物（名寄せ）の規則は Vault の `sal_member` と同じ式をスターに書いた（`first_value(member_id) over (partition by email_hash order by registered_at, member_id)`。`email_hash` が NULL なら自分自身）
  - スターには Same-As Link がないので、この式は `dim_member`・`fct_orders`・`fct_sessions` の3か所に出てくる（端末 → 人物の CTE は `fct_orders`・`fct_sessions` の2か所）。C3 では `sal_member` の1か所
- semantic model `dim_member`（entity `person`、指標 `person_count`）、`fct_orders.person_key` は foreign entity `person`（→ エッジ `fct_orders_to_dim_member`）。`fct_returns`・`fct_sessions` の `person_key` は dimension、`fct_order_lines` は素の列（C3 と同じ）
- `c1_graph` は 10 ノード・10 エッジ（`GRAPH_EXPAND` の上限ちょうど）。G1 の `GRAPH_EXPAND`（`start_node => 'fct_order_lines'` と `'fct_returns'`）が通ることで確かめた

### C4（`c4_mart`）: 会員の領域を Vault から組む

| モデル | 変更 | 読むもの |
|---|---|---|
| `c4_dim_member` | 新規 | `hub_member`・`sat_member`・`sal_member`・`link_member_device`（SQL は `c3_dim_member` と同じ） |
| `c4_fct_orders`・`c4_fct_sessions` | 写し → C1 の行を写し、`person_key` だけを付け直す（`select * replace (...)`） | C1 の `fct_orders`・`fct_sessions` + `link_member_device`・`hub_device`・`sal_member`・`hub_member` |
| `c4_fct_order_lines`・`c4_fct_returns` | 写し → 同上 | C1 の `fct_order_lines`・`fct_returns` + `c4_fct_orders` |
| ほかの5つ | 変えない（写しのまま） | C1 のスター |

- Raw Vault は M9 のもの（C2・C3 と共有）をそのまま読む。C4 のために Vault を複製していない。C4 が読むのは会員の部分だけ（`c3_mart` は読まない。manifest の依存は `c1_star`・`raw_vault`・`c4_mart` だけ）
- 人物は Vault の `sal_member` から引くので、名寄せの規則は C4 の SQL に出てこない（C3 と同じ）。`c4_dim_member` の SQL は `c3_dim_member` の写し（Information Mart の SQL を2か所に持つ）
- `select * replace` で列の順番を C1 のまま保つ。そのため C4 のファクトは C1 のファクトが `person_key` を持つことに依存する（C1 から `person_key` を外すと C4 の build が失敗する）。
  C1 の `person_key` の値は使わず、Vault の値で置き換えている（このデータでは同じ値）
- テスト: 写しは今までどおり主キーの `unique` だけ。Vault から組む会員の列（`c4_dim_member` と各ファクトの `person_key`）は C3 と同じテスト（`unique`・`not_null`・`accepted_values`・`relationships`）を持つ
- 名前は今までと同じ決め方（semantic model `c4_dim_member`、entity `c4_person`、指標 `c4_person_count` → MEASURE `person_count`、ラベル `dim_member`）

### BigQuery での確認（dbt Fusion 2.0.14・オンデマンド・2026-12-13）

- `dbt build -s "dim_member+ fct_orders+ fct_sessions+" --exclude tag:c4_mart`: `c1_star` の7モデル + テスト 34 が成功
- `dbt build -s "c4_dim_member c4_fct_orders+ c4_fct_sessions+ c4_fct_category_device_activity+"`: `c4_mart` の7モデル + テスト 12 が成功
- `mf validate-configs`（dbt-metricflow 0.16.0）: 静的な検証、BigQuery に対する検証とも ERRORS 0 / WARNINGS 0。`mf query --metrics person_count`・`c4_person_count` はどちらも 53,924
- `gen-graph --check`: `c1_graph`・`c3_graph`・`c4_graph` とも差分なし
- `diff <(sed "s/ref('c3_/ref('/" c3_mart/graph/c3_graph.sql) c1_star/graph/c1_graph.sql`、`diff <(sed "s/ref('c4_/ref('/" c4_mart/graph/c4_graph.sql) c1_star/graph/c1_graph.sql` ともに差分なし（`ref()` の先だけが違う）
- `c4_graph` の DDL が参照するテーブルはすべて `c4_mart`

同じ名前のテーブルを全列の `EXCEPT DISTINCT` で両方向に比べた（C1 vs C3、C4 vs C1。どちらもすべて 0）

| テーブル | 行数（C1 / C3 / C4） | C1 にだけ / C3 にだけ | C4 にだけ / C1 にだけ |
|---|---:|---:|---:|
| `dim_date` | 731 | 0 / 0 | 0 / 0 |
| `dim_product` | 1,393 | 0 / 0 | 0 / 0 |
| `dim_product_version` | 1,759 | 0 / 0 | 0 / 0 |
| `dim_member` | 53,924 | 0 / 0 | 0 / 0 |
| `fct_orders` | 4,681 | 0 / 0 | 0 / 0 |
| `fct_order_lines` | 13,908 | 0 / 0 | 0 / 0 |
| `fct_returns` | 396 | 0 / 0 | 0 / 0 |
| `fct_sessions` | 360,129 | 0 / 0 | 0 / 0 |
| `fct_item_views` | 2,748,246 | 0 / 0 | 0 / 0 |
| `fct_category_device_activity` | 276,430 | 0 / 0 | 0 / 0 |

- `person_key` がある行は `fct_orders` 1,336、`fct_sessions` 106,922（C3 の README と同じ）

### フェーズ B の問い（G1・R1・R2）と正解

`analyses/c0/`・`c1/`・`c4/` の結果を正解（`truth.truth_g1`・`truth_r1`・`truth_r2`）と FULL OUTER JOIN し（キーは NULL も等しいとみなす。片方にしかない行は各側の印の列で数える）、金額は 0.005、比率は 1e-6 の許容で比べた。R2 は順位ごとに X・商品・人数。
正解は自分のアカウントで `bq` から読んだ（scratchpad の比較スクリプト。dbt のモデルからは読まない）。

| 問い | 構成 | SQL | 結果 | 大きさ（行・JOIN・`GRAPH_EXPAND`・dry run） |
|---|---|---|---|---|
| G1 | C0 | `analyses/c0/g1_member_rank_net_sales.sql`（素の SQL） | 5 行すべて一致（純売上の合計 302,756.3） | 30 行・JOIN 4・0回・1.5 MB |
| G1 | C1 | `analyses/c1/g1_member_rank_net_sales_c1.sql`（Measures） | 5 行すべて一致 | 23 行・JOIN 1・2回・1.7 MB |
| G1 | C4 | `analyses/c4/g1_member_rank_net_sales_c4.sql`（Measures） | 5 行すべて一致 | 23 行・JOIN 1・2回・1.7 MB |
| R1 | C0・C1・C4 | `r1_sessions_to_first_purchase*.sql`（テーブル） | 一致（1,038 人・2,985 セッション・平均 2.8757） | 21 行・JOIN 1・0回・15.7 MB |
| R2 | C0・C1・C4 | `r2_next_order_products*.sql`（テーブル） | 一致（X = 9196652、1〜5位） | 54 行・JOIN 3・0回・0.4 MB |

- G1: 会員でない注文はランクが NULL なので、JOIN の前に `'non_member'` に置き換えた（C0 は注文ごとのランクを作る CTE で、C1・C4 は2つの `GRAPH_EXPAND` の集計で。M9 の C3 と同じ）
- C1・C4 の G1 は C3 の SQL とグラフ名だけが違う。R1・R2 は C0・C1・C3・C4 で同じ SQL（参照するテーブルだけが違う）。Measures で書けない問い（時刻の比較・注文の順番）なので、C1 でも C0 と同じ素の SQL になる

### フェーズ B の変更量（仮説 H4: ソースを1つ足すと、どこまで波及するか）

`git diff --numstat`（C0・C1・C4 は M9 のブランチとの差 = この PR。C2・C3 は main と M9 のブランチの差 = PR #86。README を除く）。
モデルは「足した」「中身（SQL）を変えた」「SQL は同じだが作り直した（上流のモデルが作り直されたため）」に分けた。

| 構成 | 変えたパス | ファイル | 追加 / 削除（行） | 足したモデル | 中身を変えたモデル | SQL は同じで作り直し | Graph |
|---|---|---:|---:|---|---|---|---|
| C0 | `models/marts/c1_star/`（`graph/` を除く） | 6 | +188 / −14（SQL +91 / −10、YAML +97 / −4） | `dim_member`（1） | `fct_orders`・`fct_order_lines`・`fct_returns`・`fct_sessions`（4） | `fct_category_device_activity`（1） | なし |
| C1 | C0 と同じファイル + `graph/c1_graph.sql` | 7 | +204 / −14 | `dim_member`（1） | ファクト 4 | `fct_category_device_activity`・`c1_graph`（2） | 生成物 +16 / −0 |
| C2 | Raw Vault + `models/c2_graph/`・`macros/c2_graph.sql` | 10 + 6 | +340 / −2 + +213 / −7 = +553 / −9 | Vault 7 + view 2・`c2_graph_members`（10） | `hub_device`（source を足しただけ。行は同じ）・`c2_graph` | — | 手で書く: マクロ +94 / −2、`c2_graph.sql` +8 / −3、`c2_graph_members.sql` +14 |
| C3 | Raw Vault + `models/marts/c3_mart/` | 10 + 7 | +340 / −2 + +228 / −25 = +568 / −27 | Vault 7 + `c3_dim_member`（8） | `hub_device`・ファクト 4 | `c3_fct_category_device_activity`・`c3_graph`（2） | 生成物 +16 / −0 |
| C4 | Raw Vault（会員の部分。M9 で C3 と共有）+ `models/marts/c4_mart/` | 10 + 7 | +340 / −2 + +211 / −10 = +551 / −12 | Vault 7 + `c4_dim_member`（8） | `hub_device`・ファクト 4（写し → `person_key` を付け直す SQL） | `c4_fct_category_device_activity`（写し）・`c4_graph`（2）。下に敷く C0 の 6 も作り直す | 生成物 +16 / −0 |

- C0 と C1 は同じ `c1_star` のファイルを変えた（git の数は同じ）。C1 にだけ効くのは YAML の semantic まわり（`count_models` で +24 行）と `c1_graph`
- Raw Vault の内訳: SQL +148 / −1、YAML +192 / −1（`hub_member`・`link_member_device`・`sat_member`・`sat_member_device`・`sal_member`・stage 2）。C2・C3・C4 で1回だけ作った
- Mart の内訳: C1 は SQL +91 / −10・YAML +97 / −4、C3 は SQL +98 / −24・YAML +114 / −1、C4 は SQL +77 / −8・YAML +118 / −2
- 問いの SQL（別に数える）: C0 3 ファイル +130、C1 3 ファイル +123、C2 4 ファイル +140 / −45、C3 3 ファイル +123、C4 3 ファイル +123

読み方

- 公開層での波及は C0・C1・C3・C4 で同じ: `dim_member` を1つ足し、ファクト4つの中身を変え、`fct_category_device_activity` を作り直す（Graph のある構成は Graph も +16 行）。
  波及の広さは構成ではなく、そろえた公開層の形（`person_key` を4つのファクトに付ける）で決まった
- 違いは公開層の下: C0/C1 は下の層がなく、名寄せの規則をスターの3モデルに書く（+188 行・1 か所の YAML）。C3・C4 は会員の Vault（+340 行・7 モデル、名寄せは `sal_member` の1か所）を足し、Mart はそれを JOIN するだけ
- **C4 は C3 に近い。** フェーズ B で入ってきたのが会員、つまり C4 が Vault に通すと決めた領域そのものなので、C4 の変更は C3 とほぼ同じになる
  - 下に要る Raw Vault は同じもの（+340 / −2）。`c4_dim_member` の SQL は `c3_dim_member` と同じ。ファクトの人物も同じ `sal_member` から引く
  - C3 との差は Mart の SQL だけ（C4 +77 / −8、C3 +98 / −24）。C4 のファクトは写しなので `select * replace` で `person_key` を差し替えれば足り、C3 のように中身（`c3_fct_sessions` の集計など）を書き直さない
  - C1 との共通点は「会員以外のモデルが写し（= C0 のスター）のまま変わらない」ことだが、フェーズ B の CRM は会員の領域しか持たないので、C3 でも会員以外のモデルは変わっていない。フェーズ B では、この差は出ない
  - C4 の利点（Vault に通さない領域はスターのまま）が変更量に出るのは、会員以外のソース（たとえば別の注文系）を足すとき。そのとき C4 は C1 に近く、C3 は Vault から作り直すことになるはず（未検証）
- C4 は C0 のスター（`c1_star`）を写しているので、C0 の変更（今回の `person_key`）にも引きずられる。C4 の build には `c1_star` の作り直しが先に要る

### 作る量（M10 のあと。`count_models.py`）

`count_models.toml` から C0・C1 の `dim_member` の除外を外し、C4 が使う Raw Vault の会員の部分を「Raw Vault（会員）」として足した（C4 の `depends_on`）。

| 構成 | モデル | SQL 行 | YAML 行（うち semantic） | semantic model | 指標（simple / ratio など） | Graph（ファイル / 行） | 問いの SQL（ファイル / 行） |
|---|---:|---:|---:|---:|---:|---:|---:|
| 共有 | 11 | 221 | 403（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C0 | 11 | 267 | 622（0） | 0 | 0 / 0 | 0 / 0 | 7 / 177 |
| C1 | 11 | 267 | 961（339） | 10 | 23 / 3 | 1 / 191 | 8 / 167 |
| Raw Vault | 35 | 547 | 922（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Raw Vault（会員） | 8 | 122 | 0（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C2（Raw Vault を含む） | 43 | 1,074 | 1,230（0） | 0 | 0 / 0 | 4 / 58 | 14 / 422 |
| C3 | 10 | 323 | 1,110（479） | 10 | 23 / 3 | 1 / 191 | 8 / 167 |
| C3（Raw Vault を含む） | 45 | 870 | 2,032（479） | 10 | 23 / 3 | 1 / 191 | — |
| C4 | 10 | 64 | 1,022（479） | 10 | 23 / 3 | 1 / 191 | 8 / 167 |
| C4（C0 + Raw Vault（会員）を含む） | 29 | 453 | 1,644（479） | 10 | 23 / 3 | 1 / 191 | — |

- Raw Vault（会員）は SQL だけを数えた（YAML は Raw Vault の YAML に混ざっていて分けられない）。`hub_device` は GA4・OMS とも共有するが、C4 の人物の引き方に要るので入れた
- フェーズ A との差: C0 は +1 モデル・SQL +73 行・YAML +69 行、C1 は YAML +93 行（うち semantic +24）・Graph +16 行、C4 は +1 モデル・SQL +55 行・YAML +110 行（うち semantic +33）

## 未解決・あとでやること

- Gemini に見える名前のうち、BigQuery のテーブル名・Graph の名前は C1 とそろえたが、MetricFlow の名前（semantic model・entity・指標）は `c4_` 付きのまま。
  C4 のエージェントに MetricFlow（`mf query` など）を使わせるなら、そこの名前は C1 と違う
- C1 の YAML（description・semantic model）を変えたら、C4 の YAML も手で合わせる。列のずれは contract で気づけるが、description と指標の式のずれは気づけない
  - 指標を足したら `measure_name` も付ける。付け忘れると `c4_graph` の MEASURE 名だけ `c4_` 付きになる（エラーにはならない。`c4_graph.sql` と `c1_graph.sql` の diff で気づける）
- `c4_graph` の description は dbt の docs にだけ残る（`property_graph` materialization は persist_docs をしない。`c1_graph` も同じ）
- フェーズ B: `c4_dim_member` は `c3_dim_member` と同じ SQL を持つ（Information Mart の SQL が2か所）。片方を直したらもう片方も直す。`EXCEPT DISTINCT`（C4 vs C1、C3 vs C1）で気づける
- フェーズ B: `c4_graph`（と `c1_graph`・`c3_graph`）は 10 ノード・10 エッジで `GRAPH_EXPAND` の上限に届いた。さらにノードかエッジを足すなら Graph を分ける
- フェーズ B: `eval/harness.yaml` の `questions` はまだ K1・K2・G2・T1・T2 だけ。G1・R1・R2 を Gemini の試行に足すのは別の作業
- 用語集（`terraform/glossary/terms.yaml`）の「人物」「会員ランク」に `c1_star`・`c4_mart` の `dim_member` の列を紐づけるのはこのブランチの外
