# bq-graph-check

BigQuery Graph / Measures（`CREATE PROPERTY GRAPH` + `MEASURE`、`GRAPH_TABLE`、`GRAPH_EXPAND` + `AGG`）を、**BigQuery に投げずにローカルで静的解析する** Rust ツール。

- エンジン: Google の OSS の SQL 解析器 GoogleSQL（[`googlesql` crate](https://crates.io/crates/googlesql) 0.4.2 を `vendor/` に置き、パッチを当てている）
- GRAPH_EXPAND は OSS の GoogleSQL にないので自作（`src/graph_expand.rs`）
- 正解は BigQuery の dry run。`cases/expected/*.json` の golden とテストで照合する

スパイクの経緯と結果（dry run と判定 7/7 一致、1 件 4〜9ms）は notes リポジトリの `20_notes/blog-bq-graph-dbt-v2/spike-bq-graph-check.md`。本番化の計画は Epic [cafenoctua/notes#105](https://github.com/cafenoctua/notes/issues/105)。

## 必要なもの
- Rust 1.97 以上（`rust-toolchain.toml` で `stable`）。`RUSTUP_TOOLCHAIN` で古い版を固定している環境では、コマンドの前に `RUSTUP_TOOLCHAIN=stable` を付ける
- 初回ビルドで、ビルド済みの GoogleSQL エンジンを GitHub Releases からダウンロードする（SHA256 検証あり）。対応ターゲットは `aarch64-apple-darwin` と `x86_64-unknown-linux-gnu`
- ローカルの判定（テスト・CLI）に BigQuery や認証は要らない

## 使い方
```bash
cargo test                                          # golden との照合テスト
cargo run --release -- check --catalog catalog.json cases/*.sql
cargo run --release -- compare                      # cases/*.sql の判定を dry run の golden と並べた表を出す
```

### `check`: SQL ファイルを判定する
```bash
bq-graph-check check --catalog <catalog.json | schema_cache/> [--project <id>] [--graph <ddl.sql> ...] [--format human|json] <files...>
```
- `--catalog` にディレクトリを渡すと `bq show --schema` のキャッシュ（`scripts/fetch_schema.sh` で作る）として読む。キャッシュには project が入らないので、BigQuery と同じ型表示にしたいときは `--project` を付ける
- 文が `CREATE PROPERTY GRAPH` のファイルは（構文木で）自動で graph DDL と判別し、ほかのファイルより先に graph として登録する（引数の順は問わない）。`--graph` で明示することもできる
- 既定（`--format human`）は、エラーのあるファイルだけを `path:line:col: message` で出す。エラーがなければ何も出さない
  ```
  cases/expand_bad_col.sql:3:7: Unrecognized name: Orders_total_amountX; Did you mean Orders_total_amount?
  ```
- `--format json` はファイルごとの判定・エラー・位置・出力スキーマを出す
  ```json
  {
    "ok": false,
    "files": [
      { "path": "cases/ddl_ok.sql", "kind": "graph_ddl", "ok": true, "error": null, "schema": null },
      { "path": "cases/expand_ok.sql", "kind": "query", "ok": true, "error": null,
        "schema": [{ "name": "customer_name", "type": "STRING" }, { "name": "revenue", "type": "NUMERIC" }, { "name": "order_count", "type": "INT64" }] },
      { "path": "cases/expand_bad_col.sql", "kind": "query", "ok": false,
        "error": { "message": "Unrecognized name: ...", "line": 3, "column": 7 }, "schema": null }
    ]
  }
  ```
- exit code: `0` = すべて OK、`1` = エラーのあるファイルがある、`2` = カタログや SQL ファイルが読めないなど、判定まで進めなかった

### `compare`: dry run との突き合わせ表
`cases/*.sql` をローカルで判定し、BigQuery dry run の golden（`cases/expected/`）と並べた表を出す。既定ではこのクレートの `catalog.json` と `cases/` を使う（`--catalog` / `--cases` で変更可）。

golden を BigQuery で作り直す（任意。dataset `dbt_graph_verify` に `stg_orders` / `stg_customers` / `shop_graph` と、`scripts/setup_bq.sql` の検証用 graph（`ge_*` / `dm_*`）が必要。dry run なので課金なし）:
```bash
bq --project_id=<your-project> query --nouse_legacy_sql < scripts/setup_bq.sql   # 初回だけ。ge_* / dm_* graph を作る
BQ_PROJECT=<your-project> sh scripts/dryrun.sh
```
golden のエラー文中の project ID は `<project>` に置き換えて保存する（どの project で作り直しても同じ golden になる）。

## golden 監視（BigQuery との差分の定期チェック）
OSS の GoogleSQL と BigQuery 本体はずれうるので、`.github/workflows/bq-graph-check-golden.yml` が週 1 回（月曜 09:00 JST。手動実行も可）`scripts/dryrun.sh` を流し、`git diff --exit-code cases/expected/` で golden に差分が出たら失敗する。失敗したら BigQuery 側の仕様変更を疑い、golden とローカル判定を見直す。

認証は Workload Identity Federation（鍵ファイルは使わない）。次が未設定のあいだ、ジョブはスキップされる:
- GCP 側: Workload Identity Pool と GitHub の OIDC provider（`https://token.actions.githubusercontent.com`、attribute condition で `assertion.repository` をこのリポジトリに絞る）を作る
- dry run 用のサービスアカウントを作り、`roles/bigquery.jobUser`（project）と `roles/bigquery.dataViewer`（dataset `dbt_graph_verify`）を付ける
- そのサービスアカウントに、pool の principalSet への `roles/iam.workloadIdentityUser` を付ける
- GitHub の secrets に `GCP_WIF_PROVIDER`（`projects/<番号>/locations/global/workloadIdentityPools/<pool>/providers/<provider>`）と `GCP_SERVICE_ACCOUNT`（メールアドレス）、variables に `BQ_PROJECT` を登録する
- 監視対象の project に `scripts/setup_bq.sql` を一度実行しておく

## BigQuery との既知差分
`tests/golden_cases.rs` で照合している。判定は合うが文面だけ違うものも含む（`#[ignore]` のテストは差分が直ったら外す）。

| case | BigQuery | ローカル |
|---|---|---|
| `ddl_measure_non_property` | measure の式がプロパティでない列を参照すると拒否（`Columns are not supported in graph measure property expressions`） | 受け付ける（`#[ignore]`） |
| `expand_in_degree2_one_root` | root が 1 つなら入次数 2 の node も受け付け、`AToHub_Hub_customer_id` のように edge 名を前に付けた列へ展開する | 入次数 2 を拒否（`#[ignore]`） |
| `expand_agg_non_measure` | `No matching signature for aggregate function AGG` を `agg(` の位置 `[3:3]` で返す | 拒否は同じ。文面と位置（引数の `[3:7]`）が違う（`#[ignore]`） |
| `expand_two_roots` | `Graph must have at least one valid edge if there are multiple node tables` | 拒否と位置は同じ。文面は `exactly one root` |
| `expand_in_degree2` | root が 2 つ（`start_node` を指定せよ）を先に報告する | 拒否と位置は同じ。入次数 2 を先に報告する |
| `ddl_derived_measure_undefined_before_cycle` | measure の式を左から解決し、循環より先に出てくる未定義の名前（`Unrecognized name: no_such`）を報告する | 拒否は同じ。measure 間の循環を先に検査し、`Recursive dependencies detected ...` を報告する（`#[ignore]`） |

## 派生 measure
`MEASURE(SUM(amount) / AGG(order_count))` のように、measure の式の中で **同じ element** の別の measure を `AGG(<measure 名>)` で参照できる（BigQuery の dry run で確認。cafenoctua/notes#98）。後ろで定義した measure も、派生 measure を参照する派生 measure も書ける。

| 書き方 | BigQuery（golden） |
|---|---|
| `AGG(<同じ element の measure>)` を含む measure（`ddl_derived_measure_ok`） | 受け付ける。型は参照先の型から決まる（`agg(total_amount) / agg(order_count)` は NUMERIC、`agg(order_count) / count(distinct customer_id)` は FLOAT64） |
| 未定義の名前を AGG に渡す（`ddl_derived_measure_undefined`） | `Unrecognized name: order_cnt; Did you mean order_id?`（名前の位置） |
| 自分自身を参照する（`ddl_derived_measure_self`） | `The column total_amount is recursive`（その measure の `MEASURE(` の位置） |
| 循環する（`ddl_derived_measure_cycle`） | `Recursive dependencies detected when resolving column m1, which include objects (m1, m2, m3)`。宣言順に解決を始め、解決中の列を並べる。位置は循環を閉じた measure の `MEASURE(` |
| AGG なしで measure を参照する（`ddl_derived_measure_without_agg`） | `MEASURE-typed arguments are only permitted in the AGG function`（参照の位置） |
| 別の element の measure を参照する（`ddl_derived_measure_other_element`） | `Unrecognized name: total_amount` |
| GRAPH_EXPAND で派生 measure を AGG で集計する（`expand_derived_measure_ok`）/ AGG なしで返す（`expand_derived_measure_without_agg`） | 通常の measure と同じ（型は導出した型、AGG なしは `Returning expressions of type MEASURE is not allowed`） |

ローカルの実装は `src/derived_measure.rs`。measure 間の依存を AST から読んで循環と AGG なしの参照を検査し、参照先の型を依存順に求める。そのうえで `agg(` を同じ文字数の `max(` に置き換え、参照先の measure を中身の型の仮想列として element table に足して GoogleSQL に解析させる（エラー位置は元 DDL のまま）。制約:
- 参照先の measure の型が MAX を取れない型（ARRAY / STRUCT など。例: `ARRAY_AGG` の measure）だと、派生 measure の型を導出できない
- 派生 measure を読む列の `lineage()` は未対応
- 参照先の measure と同じ名前の列が element table にあると、仮想列を足さずにその列の型で解析してしまう

## カタログ（テーブル定義）
2 つの形式を読める。

- `catalog.json`（手書き）: `{"project": "<省略可>", "<dataset>": {"<table>": [{"name": ..., "type": ...}]}}`。`Catalog::from_json_file`
- `bq show --schema` のキャッシュ: `<dir>/<dataset>/<table>.json` のディレクトリ規約。`catalog_input::load_bq_schema_dir(dir)`（1 テーブル分の JSON は `catalog_input::columns_from_bq_schema`）

キャッシュは dataset 単位で取る（読み取りのみ。保存されるのは列定義だけで project 名は入らない）:
```bash
BQ_PROJECT=<your-project> sh scripts/fetch_schema.sh <dataset> [out_dir]   # 既定の out_dir は schema_cache/（.gitignore 済み）
```
`bq ls` で TABLE / VIEW / MATERIALIZED_VIEW / EXTERNAL / SNAPSHOT を列挙し、`bq show --schema --format=json` を `<out_dir>/<dataset>/<table>.json` に保存する。

bq の型は GoogleSQL の型名に変換する（カタログ内の型は GoogleSQL の型の文字列表記で持つ）:

| bq show --schema | GoogleSQL |
|---|---|
| `INTEGER` / `FLOAT` / `BOOLEAN` | `INT64` / `FLOAT64` / `BOOL` |
| `RECORD`（または `STRUCT`）+ `fields` | `STRUCT<name T, ...>`（入れ子可） |
| `mode: REPEATED` | `ARRAY<T>`（REPEATED RECORD は `ARRAY<STRUCT<...>>`） |
| `RANGE` + `rangeElementType` | `RANGE<DATE>` など |
| `STRING` `BYTES` `NUMERIC` `BIGNUMERIC` `DATE` `DATETIME` `TIME` `TIMESTAMP` `INTERVAL` `GEOGRAPHY` `JSON` | そのまま |

対応していない型があると、読み込み時にファイル名と列名つきのエラーになる。

実データのキャッシュで既存 cases が `catalog.json` と同じ判定になるかは、次で確かめられる（指定しなければ `tests/fixtures/bq_schema/` を使う）:
```bash
BQ_SCHEMA_DIR=schema_cache cargo test --test catalog_input all_cases_match_golden
```

## 構成
| パス | 内容 |
|---|---|
| `src/lib.rs` | カタログ、`check()`（解析と判定）、`lineage()` |
| `src/catalog_input.rs` | `bq show --schema` のキャッシュ（ディレクトリ）からカタログを作る |
| `src/sql_type.rs` | 型名の文字列（`STRUCT<...>` / `ARRAY<...>` / `RANGE<...>` を含む）をエンジンの型に変換する |
| `src/feature_selfcheck.rs` | 起動時の自己診断。measure DDL 用の言語機能 ID を候補から決める |
| `src/graph_model.rs` | `CREATE PROPERTY GRAPH` の AST から graph のモデルを作る |
| `src/graph_expand.rs` | GRAPH_EXPAND のスキーマ導出、文字数を保つ書き換え、AGG / measure の規則チェック |
| `src/derived_measure.rs` | 派生 measure（AGG で別の measure を参照する measure）の依存の検査（循環・AGG なしの参照）と型の導出 |
| `src/main.rs` | CLI の引数解析（clap） |
| `src/cli.rs` | `check`（判定・出力・exit code）と `compare`（dry run との突き合わせ表） |
| `cases/` | 判定対象の SQL と golden（`expected/`） |
| `scripts/dryrun.sh` | cases を BigQuery の dry run に流して golden を作る |
| `scripts/setup_bq.sql` | dry run で確かめるための検証用 graph の DDL（GRAPH_EXPAND の入力制約の `ge_*`、派生 measure の `dm_*`） |
| `scripts/fetch_schema.sh` | dataset のスキーマを `bq show --schema` でキャッシュする |
| `tests/fixtures/` | 手書きの bq 形式スキーマ（`bq_schema/` は catalog.json と同じ内容、`bq_schema_nested/` は STRUCT / ARRAY / RANGE など） |
| `catalog.json` | テーブル定義（手書き）。`project` は GRAPH_NODE などの型表示に入る（省略可）。golden の `<project>` はテスト時にこの値へ戻して照合する |
| `vendor/googlesql/` | パッチ済みの googlesql crate（変更箇所に `[bq-graph-check patch]`） |

## エンジン更新時の手順
`FEATURE_SQL_GRAPH_MEASURE_DDL`（measure 付き DDL）は GoogleSQL の「リリース済み最大セット」に入っておらず、wire 値で追加有効化している。値はエンジンのビルドでずれうる（同梱エンジンは 14126、上流 options.proto は 14125）ので、起動時（`Catalog::from_json_file` と最初の解析）に measure 付きの最小 DDL を候補 ID で順に解析して決める（`src/feature_selfcheck.rs`）。

googlesql crate やエンジンを更新したら:
1. `RUSTUP_TOOLCHAIN=stable cargo test` を回す。`engine self-check failed: FEATURE_SQL_GRAPH_MEASURE_DDL ...` で落ちたら、ID がずれている
2. 新しい値を探す。エンジンの生成バインディング（googlesql-wasm の `FeatureSqlGraphMeasureDdl`）か上流 `options.proto` を見る。見つからなければ近い範囲（例: 14100..14140）を 1 つずつ `resolve_measure_ddl_feature(&[id])` で試す
3. 見つけた値を `MEASURE_DDL_FEATURE_CANDIDATES` の先頭に足し、`tests/feature_selfcheck.rs` の期待値を更新する
