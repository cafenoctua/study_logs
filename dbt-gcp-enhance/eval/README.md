# eval

採点と Gemini の試行・集計。実装は notes#110 の sub-issue（U1〜U8）。

## 採点（U1 notes#131）

回答 SQL を BigQuery で流し、結果を正解（`truth.truth_<問い>`）と照合して、`eval.attempts` に1行書く。
人（`human`）・MetricFlow（`mf`）・Gemini（`gemini`）の回答を同じ仕組みで採点する。

### 準備

```sh
cd dbt-gcp-enhance/eval
uv sync
# ADC で sa-eval を impersonate しておく（鍵は作らない）
# gcloud auth application-default login --impersonate-service-account=<sa-eval のメール>

# eval.attempts を作る（一度だけ。データセット eval は Terraform が作る）
uv run dbt-gcp-eval init --project <PROJECT_ID>
```

### 使い方

```sh
# 1本を採点して記録する
uv run dbt-gcp-eval score --project <PROJECT_ID> \
  --config C0 --question K1 --answerer human --sql-file answers/human/C0/K1.sql

# Gemini の回答（段階 a / b と試行の番号を付ける）
uv run dbt-gcp-eval score --project <PROJECT_ID> \
  --config C3 --question G1 --answerer gemini --stage b --trial 2 --sql "SELECT ..."

# 書かずに結果だけ見る
uv run dbt-gcp-eval score ... --no-write --json

# 人の回答をまとめて（answers/human/<構成>/<問い>.sql）
uv run dbt-gcp-eval score-human --project <PROJECT_ID>
```

- `PROJECT_ID` を環境変数に入れておけば `--project` は省ける
- SQL の中の `${PROJECT_ID}` はプロジェクト ID に置き換えて流す（記録する `sql_text` は置き換える前のまま）
- 段階は Gemini だけ `a`（スキーマだけ）/ `b`（dbt docs + Knowledge Catalog）。人と `mf` は `n/a`

### 照合のしかた（`specs/questions.yaml`）

問いごとに、キー列・値の列・許容誤差・順位を比べるかを決めてある。列は `scripts/data/50_truth.sql` の正解テーブルに合わせた。

| 問い | キー | 必ず比べる | あれば比べる | 許容誤差 | 並び |
|---|---|---|---|---|---|
| K1 | `order_date`, `category` | `sales_amount` | — | 0.01 | 順不同 |
| K2 | `category` | `cvr`（0〜1） | `viewers`, `purchasers` | cvr 0.0001 | 順不同 |
| G1 | `member_rank` | `net_sales` | `gross_sales`, `refund_amount`, `orders`, `persons` | 金額 0.01 | 順不同 |
| G2 | （1行） | `avg_items_per_order`, `avg_order_value` | `orders`, `items`, `sales_amount` | 0.001 / 0.01 | — |
| T1 | `category` | `sales_amount` | — | 0.01 | 順不同 |
| T2 | `product_id` | `quantity_before`, `quantity_after` | 価格・改定日・日数・1日あたり | 価格 0.01、1日あたり 0.001 | 順不同 |
| R1 | （1行） | `avg_sessions_to_first_purchase` | `persons`, `sessions` | 0.001 | — |
| R2 | （順位） | `anchor_product_id`, `product_id` | `persons`, `anchor_persons` | 0 | `rank_no` の順。同じ `persons` どうしは順不同 |

- 列名は大文字小文字を区別しない。答えの余分な列は無視する。必要な列がなければ不正解
- NULL は NULL とだけ一致する。日付は ISO 形式にして比べる。キーの数値は値で比べる（`1` と `1.0` は同じ）
- 許容誤差は「|答え - 正解| <= max(abs, rel × |正解|)」。正解が丸めてある列は、その丸めの幅を許す
- 不正解の理由（足りないキー・違う値など）を `reason` に残す

### 記録する指標

| 列 | 取り方 |
|---|---|
| `correct` / `reason` | 上の照合 |
| `join_count` / `cte_count` | sqlglot（BigQuery 方言）。CTE・サブクエリの中も数える。カンマ結合と UNNEST も JOIN 1つ。読めない SQL（GQL の `GRAPH_TABLE` など）は NULL にして `parse_error` に理由を残す |
| `line_count` | 空行とコメントだけの行を除いた行数 |
| `bytes_processed` / `bytes_billed` / `slot_ms` | 回答 SQL を流したジョブの統計。キャッシュは使わない。1ジョブの上限は `--max-bytes-billed`（既定 10 GiB） |
| `result_hash` | 結果のハッシュ（列名は小文字、列順と行順によらない）。同じ結果かどうかの目印 |

テーブルの定義は `ddl/attempts.sql`。同じ回答を採点し直すと `attempt_key` が同じ行が増えるので、集計では `scored_at` が最新の行を使う。

### テスト

```sh
uv run pytest
```

BigQuery は `Warehouse`、Conversational Analytics API は `ChatClient` の interface の後ろに隠してあり、テストでは偽物を使う。Google Cloud には接続しない。

## Gemini の試行（U6 notes#136）

Conversational Analytics API（`geminidataanalytics.googleapis.com`）の stateless chat に、構成ごとの公開層を inline context で渡して問いを解かせる。
保存型のエージェントは作らない。応答の `generated_sql` を上の採点に渡し、`eval.attempts` に `answerer = gemini` で書く。

```sh
# リクエストを組んで out/dry-run/ に書くだけ（認証も API も使わない）
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID> --dry-run

# 構成 × 問い × 段階 × 試行を回す（eval.attempts にある試行は飛ばす）
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID>

# 1構成 × 1問 × 1回だけ
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID> --config C1 --question K1 --stage a --trials 1
```

- 設定は `harness.yaml`（構成ごとの公開層・段階・試行の数・回す問い・モデル）、問いの文は `specs/prompts_ja.yaml`
- 公開層: C0 は Mart だけ、C1・C3・C4 は Mart と Graph、C2 は Graph と履歴 view。テーブル名は dbt のモデルができたら埋める（今は空で、空の構成は回さない）
- 段階: (a) は何も足さない。(b) は persist_docs で BigQuery に書いた description に任せる（`descriptions: bigquery`）。dbt の `manifest.json` の description を inline の `Schema` / `Field` で渡すこともできる（`descriptions: dbt_manifest`）
- 生の応答（リクエスト・応答のメッセージ・エラー）は `out/<run_id>/<構成>/<問い>/<段階>_<試行>.json` に保存する（git に入れない）。`eval.attempts.source_path` から辿れる
- 応答に `generated_sql` が複数あるときは最後のものを採点する。SQL がない応答は不正解（`SQL がない`）として記録する
- API の呼び出しが失敗した試行は記録しない（次の実行でやり直される）
- 呼び出しは `sa-eval`（`roles/geminidataanalytics.dataAgentStatelessUser`）を ADC で impersonate して行う

注意: 段階 (a) の前に persist_docs が効いていると、API が BigQuery の description を読んでしまい (a) と (b) の差が出ない可能性がある。(a) は persist_docs を流す前に回すか、description が入っていないことを確かめてから回す。

## ファイル

| パス | 中身 |
|---|---|
| `src/dbt_gcp_eval/compare.py` | 結果と正解の照合、結果のハッシュ |
| `src/dbt_gcp_eval/sql_metrics.py` | JOIN 数・行数・CTE 数 |
| `src/dbt_gcp_eval/warehouse.py` | BigQuery の interface と本物の実装 |
| `src/dbt_gcp_eval/scoring.py` | 1回の回答を採点して `eval.attempts` の1行にする |
| `src/dbt_gcp_eval/cli.py` | CLI（`init` / `score` / `score-human` / `gemini-run`） |
| `src/dbt_gcp_eval/gemini.py` | Conversational Analytics API のリクエストの組み立て・呼び出し・ループ |
| `specs/questions.yaml` | 問いごとの照合の決めごと |
| `specs/prompts_ja.yaml` | 問いの文（日本語）と結果の列 |
| `harness.yaml` | Gemini の試行の設定 |
| `ddl/attempts.sql` | `eval.attempts` の DDL |
| `answers/human/` | 人の回答 SQL |
