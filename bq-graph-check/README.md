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
cargo test                 # golden との照合テスト
cargo run --release        # cases/*.sql をローカルで判定し、dry run の golden と並べた表を出す
```

golden を BigQuery で作り直す（任意。dataset `dbt_graph_verify` に `stg_orders` / `stg_customers` / `shop_graph` が必要。dry run なので課金なし）:
```bash
BQ_PROJECT=<your-project> sh scripts/dryrun.sh
```

## 構成
| パス | 内容 |
|---|---|
| `src/lib.rs` | カタログ、`check()`（解析と判定）、`lineage()` |
| `src/feature_selfcheck.rs` | 起動時の自己診断。measure DDL 用の言語機能 ID を候補から決める |
| `src/graph_model.rs` | `CREATE PROPERTY GRAPH` の AST から graph のモデルを作る |
| `src/graph_expand.rs` | GRAPH_EXPAND のスキーマ導出、文字数を保つ書き換え、AGG / measure の規則チェック |
| `src/main.rs` | dry run との突き合わせ表を出す CLI |
| `cases/` | 判定対象の SQL と golden（`expected/`） |
| `catalog.json` | テーブル定義。`project` は golden を作った BigQuery の project（GRAPH_NODE などの型表示に入る。省略可） |
| `vendor/googlesql/` | パッチ済みの googlesql crate（変更箇所に `[bq-graph-check patch]`） |

## エンジン更新時の手順
`FEATURE_SQL_GRAPH_MEASURE_DDL`（measure 付き DDL）は GoogleSQL の「リリース済み最大セット」に入っておらず、wire 値で追加有効化している。値はエンジンのビルドでずれうる（同梱エンジンは 14126、上流 options.proto は 14125）ので、起動時（`Catalog::from_json_file` と最初の解析）に measure 付きの最小 DDL を候補 ID で順に解析して決める（`src/feature_selfcheck.rs`）。

googlesql crate やエンジンを更新したら:
1. `RUSTUP_TOOLCHAIN=stable cargo test` を回す。`engine self-check failed: FEATURE_SQL_GRAPH_MEASURE_DDL ...` で落ちたら、ID がずれている
2. 新しい値を探す。エンジンの生成バインディング（googlesql-wasm の `FeatureSqlGraphMeasureDdl`）か上流 `options.proto` を見る。見つからなければ近い範囲（例: 14100..14140）を 1 つずつ `resolve_measure_ddl_feature(&[id])` で試す
3. 見つけた値を `MEASURE_DDL_FEATURE_CANDIDATES` の先頭に足し、`tests/feature_selfcheck.rs` の期待値を更新する
