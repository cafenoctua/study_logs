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

golden を BigQuery で作り直す（任意。dataset `dbt_graph_verify` に `stg_orders` / `stg_customers` / `shop_graph` が必要。dry run なので課金なし）:
```bash
BQ_PROJECT=<your-project> sh scripts/dryrun.sh
```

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
| `src/main.rs` | CLI の引数解析（clap） |
| `src/cli.rs` | `check`（判定・出力・exit code）と `compare`（dry run との突き合わせ表） |
| `cases/` | 判定対象の SQL と golden（`expected/`） |
| `scripts/fetch_schema.sh` | dataset のスキーマを `bq show --schema` でキャッシュする |
| `tests/fixtures/` | 手書きの bq 形式スキーマ（`bq_schema/` は catalog.json と同じ内容、`bq_schema_nested/` は STRUCT / ARRAY / RANGE など） |
| `catalog.json` | テーブル定義（手書き）。`project` は golden を作った BigQuery の project（GRAPH_NODE などの型表示に入る。省略可） |
| `vendor/googlesql/` | パッチ済みの googlesql crate（変更箇所に `[bq-graph-check patch]`） |

## エンジン更新時の手順
`FEATURE_SQL_GRAPH_MEASURE_DDL`（measure 付き DDL）は GoogleSQL の「リリース済み最大セット」に入っておらず、wire 値で追加有効化している。値はエンジンのビルドでずれうる（同梱エンジンは 14126、上流 options.proto は 14125）ので、起動時（`Catalog::from_json_file` と最初の解析）に measure 付きの最小 DDL を候補 ID で順に解析して決める（`src/feature_selfcheck.rs`）。

googlesql crate やエンジンを更新したら:
1. `RUSTUP_TOOLCHAIN=stable cargo test` を回す。`engine self-check failed: FEATURE_SQL_GRAPH_MEASURE_DDL ...` で落ちたら、ID がずれている
2. 新しい値を探す。エンジンの生成バインディング（googlesql-wasm の `FeatureSqlGraphMeasureDdl`）か上流 `options.proto` を見る。見つからなければ近い範囲（例: 14100..14140）を 1 つずつ `resolve_measure_ddl_feature(&[id])` で試す
3. 見つけた値を `MEASURE_DDL_FEATURE_CANDIDATES` の先頭に足し、`tests/feature_selfcheck.rs` の期待値を更新する
