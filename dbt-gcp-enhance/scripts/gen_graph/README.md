# gen_graph

MetricFlow の `semantic_manifest.json` を読み、BigQuery Property Graph（Measures 付き）を作る dbt モデルを生成する。
指標の定義は MetricFlow（semantic model）の1か所に置き、Graph と Measures はそこから作る（設計ノートの H6）。

- 生成物は `materialized='property_graph'` のモデル。中身は `CREATE PROPERTY GRAPH <name>` に続く部分（`NODE TABLES (...)` と `EDGE TABLES (...)`）で、テーブルは `{{ ref() }}` で参照する
- Google Cloud には接続しない。manifest を読んで SQL ファイルを書くだけ

## 使い方

```sh
cd dbt-gcp-enhance/scripts/gen_graph
uv run gen-graph \
  --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c1_graph \
  --out ../../dbt/models/marts/c1_star/graph \
  --include-semantic-models fct_orders,fct_order_lines,dim_members   # 省略すると全部
```

- この dbt プロジェクトでは C1 と C4 の semantic model が同じ manifest に入るので、`--include-semantic-models` を必ず付ける（コマンドは `dbt/README.md` の「C1 の Graph」）

- `<out>/<graph-name>.sql` に書く。生成したファイルはコミットする
- `--check` を付けると書き込まず、ディスク上のファイルと違えば終了コード 1（CI 用）。入力エラーは 2
- 標準出力に、生成したノード・エッジ・MEASURE と、生成しなかった指標とその理由を出す

テスト: `uv run pytest`（golden を更新するときは `UPDATE_GOLDEN=1 uv run pytest`）

## 読める manifest の形

どちらの形も読める。`tests/fixtures/` に同じスターを2つの形で置いてあり、同じ SQL になることをテストしている。

| | 新しい書式（Fusion / dbt Core 1.12。モデルの YAML に `semantic_model:`） | 古い書式（top-level の `semantic_models:` と `measures:`） |
|---|---|---|
| `semantic_models[].measures` | 空 | measure が入る |
| simple 指標の集計 | `type_params.metric_aggregation_params`（`semantic_model`・`agg`・`non_additive_dimension` など） | `type_params.measure.name` → measure を探す |
| 集計する式 | `metric_aggregation_params.expr`（Fusion）→ `type_params.expr` → 指標名 の順 | measure の `expr` → measure 名 |

共通で使うフィールド: `semantic_models[].{name, node_relation.alias, entities[{name, type, expr, description}], dimensions[{name, type, expr, description}], config.meta}`、`metrics[].{name, type, description, filter, type_params, config.meta}`。

## ref() するモデル名の決め方

semantic_manifest.json にはモデル名そのものがないので、次の順で決める。

1. semantic model の `config.meta.gen_graph.ref`（明示した名前）
2. `node_relation.alias`（dbt の `alias` を設定していなければモデル名と同じ）
3. semantic model 名（Fusion では既定でモデル名と同じ）

モデルに `alias` を設定したときは、1 の meta で正しいモデル名を書く。

```yaml
models:
  - name: dim_products
    config:
      alias: product_master
    semantic_model:
      enabled: true
      config:
        meta:
          gen_graph:
            ref: dim_products
```

## ラベルと MEASURE 名の上書き

既定では、ノードのラベル（エイリアス）は semantic model 名、MEASURE 名は指標名になる。meta で上書きできる。

| 上書きするもの | manifest のフィールド | YAML（Fusion の新しい書式） | 既定 |
|---|---|---|---|
| ノードのエイリアス・ラベル | `semantic_models[].config.meta.gen_graph.label` | モデルの `semantic_model: config: meta: gen_graph: label:` | semantic model 名 |
| MEASURE 名 | `metrics[].config.meta.gen_graph.measure_name` | 指標の `config: meta: gen_graph: measure_name:` | 指標名 |

```yaml
models:
  - name: c4_fct_orders
    config:
      alias: fct_orders
    semantic_model:
      enabled: true
      config:
        meta:
          gen_graph:
            ref: c4_fct_orders
            label: fct_orders        # ノードのラベルを C1 と同じにする
    metrics:
      - name: c4_order_count
        type: simple
        agg: count
        expr: order_id
        config:
          meta:
            gen_graph:
              measure_name: order_count   # MEASURE 名を C1 と同じにする
```

- 使いどころ: 1つの dbt プロジェクトでは semantic model・指標の名前が一意なので、同じスターを写した C4 は `c4_` を付けている。上書きで Graph の名前を C1 とそろえる
- Fusion 2.0.14 の `dbt parse` は、指標の `config.meta` を `semantic_manifest.json` の `metrics[].config.meta` にそのまま書く（確認済み）。古い書式（dbt Core）でも同じ場所
- エッジのエイリアス（`<元のラベル>_to_<先のラベル>`）、`SOURCE KEY ... REFERENCES`・`DESTINATION KEY ... REFERENCES`、根、レポートはすべて上書きしたラベルを使う。`ref()` は変わらない（上の「ref() するモデル名の決め方」）
- `measure_name` は simple 指標で MEASURE を作るときだけ効く（ratio などは MEASURE にならない）
- 値は識別子（英数字と `_`）の文字列にする。そうでなければ入力エラー（終了コード 2）
- レポートのノード・MEASURE の行に、元の semantic model 名・指標名を出す

生成前に止めるもの（入力エラー、終了コード 2）

- ノードのラベルが重複する（例: C1 と C4 の semantic model を `--include-semantic-models` なしで1つの Graph に入れたとき）
- ラベルがエッジのエイリアスとぶつかる
- MEASURE 名が重複する（ノードをまたいでも）。BigQuery で通るかは確かめていないが、同じ名前の MEASURE は `GRAPH_EXPAND` で区別しにくいので止める
- MEASURE 名と同じ名前の通常のプロパティが、グラフのどこかのノードにある。BigQuery の `CREATE PROPERTY GRAPH` が
  `Property '<name>' is defined as MEASURE, but there are other declarations with the same name` で失敗するため（M4 で確認）。
  MEASURE が参照する列はプロパティとして足すので、その列名もここで調べる。通常のプロパティどうし（`category` など）は同じ名前でよい

## 変換ルール

| MetricFlow | Property Graph |
|---|---|
| semantic model | ノードテーブル。エイリアスとラベルは semantic model 名（`config.meta.gen_graph.label` で上書きできる） |
| primary entity（なければ最初の unique entity） | ノードの `KEY`。expr は列名であること |
| entity・dimension | `PROPERTIES (...)` に並べる。dimension の expr が名前と違えば `<expr> AS <name>`。description は `OPTIONS(description=...)` |
| A の foreign entity が B の KEY の entity と同じ名前 | 多対一のエッジ A → B（エイリアスは `<A のラベル>_to_<B のラベル>`）。A のテーブルをそのまま使い、`KEY (A の KEY)`、`SOURCE KEY (A の KEY) REFERENCES A`、`DESTINATION KEY (外部キー) REFERENCES B`、`NO PROPERTIES` |
| simple 指標 | 持ち主のノードに `MEASURE(<集計>) AS <指標名>`（`config.meta.gen_graph.measure_name` で上書きできる） |
| ratio / derived / cumulative / conversion | 生成しない（MetricFlow に残す）。レポートに出す |

集計の対応:

| agg | MEASURE の中身 |
|---|---|
| sum / min / max | `SUM(expr)` / `MIN(expr)` / `MAX(expr)` |
| average | `AVG(expr)` |
| count | `COUNT(expr)` |
| count_distinct | `COUNT(DISTINCT expr)` |
| sum_boolean | `SUM(CASE WHEN expr THEN 1 ELSE 0 END)`（MetricFlow と同じ書き換え） |
| sum / count で expr が `1`・`*` | `COUNT(<ノードの KEY>)`（measure では `COUNT(*)`・`COUNT(1)` が使えない） |
| percentile / median | 生成しない |

ほかに生成しないもの: `filter` 付きの simple 指標（measure の集計に WHERE は書けない）、`non_additive_dimension` 付き（半加法）、`is_private` の指標。

- `PROPERTIES ALL COLUMNS` と `MEASURE` は一緒に書けない（構文上、`MEASURE` は `PROPERTIES (...)` の中だけ）。なのでプロパティは semantic model に書いた entity・dimension と、MEASURE が参照する列だけになる
- MEASURE が参照する列は、プロパティになければ足す（公式の例はすべて、集計する列をプロパティにも入れている）
- 入次数 0 のノード（GRAPH_EXPAND の根）をレポートに出す。2つ以上なら `start_node` が要る
- 1つの根から同じノードに2通り以上でたどり着くとき（例: 明細 → 注文 → 日付 と 明細 → 日付）は警告を出す。
  GRAPH_EXPAND は失敗しないが、そのノードの列がエッジごとに分かれ `<エッジ名>_<ノード>_<プロパティ>` という名前になる（BigQuery で確認）

## BigQuery の構文の根拠

- [Graph の Measures](https://docs.cloud.google.com/bigquery/docs/graph-measures): `MEASURE(<式>) AS <名前> [OPTIONS(...)]`、使える集計は SUM・AVG・COUNT・MIN・MAX（DISTINCT 可）、`COUNT(*)`・`COUNT(1)`・WHERE 付き集計・ウィンドウ関数・サブクエリは不可。多対多の中間テーブルは「中間テーブルをノードにして、そのテーブル自身から各ディメンションへ多対一のエッジ（SOURCE = 中間テーブル）」。エッジに新しいプロパティがなければ `NO PROPERTIES`
- [Graph のスキーマ文](https://docs.cloud.google.com/bigquery/docs/reference/standard-sql/graph-schema-statements): `NODE TABLES` は必須、`EDGE TABLES` は任意。同じテーブルを複数の要素に使うときはエイリアス必須。`KEY` を省くとテーブルの主キーを使う（dbt のテーブルにはないので明示する）。`REFERENCES` の後ろはエイリアス

## BigQuery / Fusion で確かめたこと（M4、dbt Fusion 2.0.14・オンデマンド）

C1 のスター（`dbt/models/marts/c1_star/`）の semantic model から生成した `c1_graph` で確かめた。

- Fusion 2.0.14 の `dbt parse` は、有償プラットフォームがなくても `target/semantic_manifest.json` を書く（semantic manifest の検証だけ dbt1005 の warning で飛ばす）。形は「新しい書式」で、このスクリプトはそのまま読めた
- 生成した DDL は `property_graph` materialization でそのまま通る（`LABEL ... PROPERTIES`、`MEASURE(...) OPTIONS(description=...)`、`<expr> AS <name>` のプロパティ）
- `MEASURE(SUM(case when not is_cancelled then line_amount else 0 end))` のような CASE 入りの集計も通り、正解と一致した
- エッジの向き: BigQuery は SOURCE / DESTINATION ではなく多対一の関係から根を決める。このスクリプト（子 → 親で書く）が出す根と、BigQuery のエラーメッセージ（`Root node tables found: ...`）が一致した。親 → 子で書いた smoke の Graph（`dbt/models/smoke/`）も、明細を根として `start_node` なしで通る
- GRAPH_EXPAND の結果は根からの LEFT JOIN。根から届かない行は出てこない
  - 例: `fct_returns → fct_order_lines` のエッジを張ると根は `fct_returns` だけになり、`start_node` なしの GRAPH_EXPAND は返品のある明細（金額で全体の約 3%）だけを集計する。C1 ではこのエッジを張らず、根を2つ（`fct_order_lines`・`fct_returns`）にして `start_node` を必須にした
- 根が2つのグラフで `start_node` を省くとエラーになる（`The graph has multiple root node tables (2), but no start_node was provided`）
- 2つの根から同じノード（`fct_orders`・`dim_product`）に届くのは問題ない。1つの根から2通りで届くときも失敗はせず、列名が `<エッジ名>_<ノード>_<プロパティ>` に分かれる
- プロパティ名はグラフ全体で見られる。別のノードでも、MEASURE と通常のプロパティに同じ名前を付けると `CREATE PROPERTY GRAPH` が失敗する（`Property 'order_line_count' is defined as MEASURE, but there are other declarations with the same name`）。
  このスクリプトは生成前にエラーにする（上の「ラベルと MEASURE 名の上書き」）。通常のプロパティどうし（`category` など）は同じ名前でよい
- ラベル・MEASURE 名を上書きした `c4_graph`（M8）も `dbt build` で通り、`c1_graph` と同じ `GRAPH_EXPAND` の列名で正解と一致した
- エッジのないノード（`fct_category_device_activity`）も根になり、`start_node` で指定して `GRAPH_EXPAND` できる。根でないノード（`dim_product_version`）も `start_node` にできる

## 未確認

- MEASURE が「プロパティ」ではなく「列」を直接参照できるか（指標名と列名が同じときに効く。レポートに警告を出す）。C1 では指標名と列名をぶつけていないので試していない
