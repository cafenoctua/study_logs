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

golden を BigQuery で作り直す（任意。dataset `dbt_graph_verify` に `stg_orders` / `stg_customers` / `shop_graph` と、`scripts/setup_bq.sql` の検証用 graph（`ge_*`）が必要。dry run なので課金なし）:
```bash
bq --project_id=<your-project> query --nouse_legacy_sql < scripts/setup_bq.sql   # 初回だけ。ge_* graph を作る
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

## 構成
| パス | 内容 |
|---|---|
| `src/lib.rs` | カタログ、`check()`（解析と判定）、`lineage()` |
| `src/graph_model.rs` | `CREATE PROPERTY GRAPH` の AST から graph のモデルを作る |
| `src/graph_expand.rs` | GRAPH_EXPAND のスキーマ導出、文字数を保つ書き換え、AGG / measure の規則チェック |
| `src/main.rs` | dry run との突き合わせ表を出す CLI |
| `cases/` | 判定対象の SQL と golden（`expected/`） |
| `scripts/dryrun.sh` | cases を BigQuery の dry run に流して golden を作る |
| `scripts/setup_bq.sql` | GRAPH_EXPAND の入力制約を dry run で確かめるための検証用 graph（`ge_*`）の DDL |
| `catalog.json` | テーブル定義 |
| `vendor/googlesql/` | パッチ済みの googlesql crate（変更箇所に `[bq-graph-check patch]`） |
