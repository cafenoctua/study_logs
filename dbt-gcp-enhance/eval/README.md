# eval

採点と Gemini の試行・集計。実装は notes#110 の sub-issue（U1〜U8）。

## 採点（U1 notes#131）

回答 SQL を BigQuery で流し、結果を正解（`truth.truth_<問い>`）と照合して、`eval.attempts` に1行書く。
人（`human`）・MetricFlow（`mf`）・Gemini（`gemini`）の回答を同じ仕組みで採点する。

### 準備

```sh
cd dbt-gcp-enhance/eval
uv sync
# sa-eval を impersonate する（鍵は作らない）。ADC は人のままにして、このプロセスの中だけで impersonate する
# （ADC そのものを sa-eval にすると、同じ ADC を使う dbt が動かなくなる）。--impersonate-service-account でも可
export IMPERSONATE_SERVICE_ACCOUNT=<sa-eval のメール>   # terraform output sa_eval_email

# eval.attempts と集計の view eval.accuracy を作る（何度流してもよい。足した列は ALTER で足す。データセット eval は Terraform が作る）
uv run dbt-gcp-eval init --project <PROJECT_ID>
```

### 使い方

```sh
# 1本を採点して記録する
uv run dbt-gcp-eval score --project <PROJECT_ID> \
  --config C0 --question K1 --answerer human --sql-file answers/human/C0/K1.sql

# Gemini の回答（段階 kc_off / kc_on と試行の番号を付ける）
uv run dbt-gcp-eval score --project <PROJECT_ID> \
  --config C3 --question G1 --answerer gemini --stage kc_on --trial 2 --sql "SELECT ..."

# 書かずに結果だけ見る
uv run dbt-gcp-eval score ... --no-write --json

# 人の回答をまとめて（answers/human/<構成>/<問い>.sql）
uv run dbt-gcp-eval score-human --project <PROJECT_ID>

# 正答率（eval.accuracy。混入を除く）
uv run dbt-gcp-eval accuracy --project <PROJECT_ID>
```

- `PROJECT_ID` を環境変数に入れておけば `--project` は省ける
- SQL の中の `${PROJECT_ID}` はプロジェクト ID に置き換えて流す（記録する `sql_text` は置き換える前のまま）
- 段階は Gemini だけ `kc_off`（Knowledge Catalog なし）/ `kc_on`（あり）/ `kc_import`（あり + 用語集をエージェントに取り込む）。人と `mf` は `n/a`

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
| X1 | `category` | `persons`, `lines`, `sales_amount` | — | 金額 0.01 | 順不同 |
| X2 | `member_rank` | `persons`, `orders`, `gross_sales`, `refund_amount`, `refund_rate`, `sessions`, `sessions_per_person` | — | 金額 0.01、比率 0.0001 | 順不同 |
| X3 | （順位） | `product_a`, `product_b`, `orders`, `return_order_rate` | `rank_no` | 比率 0.0001 | `rank_no` の順。同じ `orders` どうしは順不同 |
| X4 | `hop` | `products`, `sales_amount` | `seed_product_id` | 金額 0.01 | 順不同 |
| X5 | `member_rank` | `persons`, `avg_sessions_between` | `sessions` | 0.0001 | 順不同 |

- X1〜X5 はフェーズ C（関係を何段もたどる問い・複数の指標を同時に出す問い）。正解は `scripts/data/60_truth_phase_c.sql`。C3 は C4 と同じ Mart なので解かない。Gemini は `kc_import` の段階だけ流す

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
| `contaminated` / `contamination_refs` | 混入（下）。公開層の外の参照を `table:…` / `graph:…` / `feature:GRAPH_TABLE` などで残す |

テーブルの定義は `ddl/attempts.sql`。同じ回答を採点し直すと `attempt_key` が同じ行が増えるので、集計では `scored_at` が最新の行を使う。

### 混入（構成の公開層の外を使った回答）

回答 SQL が参照しているものを、その構成で使ってよいもの（`harness.yaml` の `configs.<構成>` の `tables` / `property_graphs` / `measures`）と比べ、外のものを参照していたら `contaminated = TRUE` にする。誤答とは別の結果で、`correct` は結果の照合のまま残す。人・`mf`・Gemini のどの回答にも当てる。

- 例: C0 での `GRAPH_TABLE` / `GRAPH_EXPAND`（`property_graphs` がない構成）、`MEASURE(` / `AGG(`（`measures: true` でない構成）、`stg_` のテーブル、`raw_vault`、`src` / `truth` / `eval` のデータセット、ほかの構成のデータセット、ほかのプロジェクト、`INFORMATION_SCHEMA`
- 参照の取り方: sqlglot（BigQuery 方言）のテーブル。sqlglot が読めない SQL（`GRAPH_TABLE` など）は正規表現（バッククォートの名前、`FROM` / `JOIN` のあとのドット区切りの名前）。`GRAPH_TABLE(<graph>)` / `GRAPH_EXPAND(<graph>)` の Graph と構文はいつも正規表現で見る。コメントと文字列の中は見ない。CTE と「別名.配列」（暗黙の UNNEST）は除く。`${PROJECT_ID}` は置き換えてから調べる
- 公開層が未設定（`tables` も `property_graphs` も空）の構成は判定できないので `contaminated = NULL`
- 集計（`ddl/accuracy.sql` の view `eval.accuracy`、`dbt-gcp-eval accuracy`、`score-human` / `gemini-run` の最後の行）では、混入した回答を正答率の分母からも外し、件数だけ出す。`NULL` の行は分母に入れ、件数を別に出す

### テスト

```sh
uv run pytest
```

BigQuery は `Warehouse`、Conversational Analytics API は `ChatClient`（chat）と `AgentClient`（データエージェント）、Knowledge Catalog は `KcChecker` の interface の後ろに隠してあり、テストでは偽物を使う。Google Cloud には接続しない。

## Gemini の試行（U6 notes#136）

Conversational Analytics API（`geminidataanalytics.googleapis.com`、GA の v1）の**データエージェント**に問いを解かせる。
構成ごとにエージェントを1つ作り（ID は `dbt-gcp-c0`〜`dbt-gcp-c4`）、chat は `ChatRequest.data_agent_context`（published context、会話は保存しない）で送る。
応答の `generated_sql` を上の採点に渡し、`eval.attempts` に `answerer = gemini` で書く。

### 段階: KC なし（`kc_off`）/ KC あり（`kc_on`）/ KC あり + 用語集の取り込み（`kc_import`）

仮説 H5「dbt の意味（業務用語集 + dbt のメタデータ）を Knowledge Catalog に入れると Gemini の正答率が上がる」を見る。

- 業務の定義（売上の定義・キャンセル除外・返品の扱い・タイムゾーン・現在のカテゴリ など）は **Knowledge Catalog の業務用語集だけ**に置く（Terraform で別に作る）。Gemini に渡す問いの文・system instruction・エージェントの context には書かない
  - 問いの文は `specs/prompts_ja.yaml` の `text_user`（期間・粒度・ほしい結果だけ）と結果の列。`text`（業務の定義まで書いた文）は人の回答（U2/U3）用で、Gemini には渡さない
- persist_docs で BigQuery に書いた dbt の description は、どちらの段階でも読める（段階の差にしない）
- データエージェントは Knowledge Catalog にある文脈を自動で使い、リクエストで切り替える項目はない。そこで**流す順番で分ける**:
  1. 業務用語集と dbt のメタデータの取り込みを作る**前**に、`kc_off` を全部流す
  2. 業務用語集（Terraform）と dbt のメタデータの取り込みを作る
  3. `kc_on` を流す
  4. `agents-sync --stage kc_import` で用語集を写したエージェントを作り、`kc_import` を流す
- `kc_import` を足した理由（cafenoctua/notes#137）: `kc_on` で、列に紐づけた用語を API のデータエージェントが読んだ形跡がなかった（正答率 31/75 → 32/75、G2 は用語「平均注文額」の定義どおりに絞らなかった）。
  v1 の Context には Knowledge Catalog の用語集を参照する項目がなく、あるのはインラインの `glossary_terms` だけ。
  BigQuery の画面には「Knowledge Catalog の用語集を取り込む」操作があるので、同じことを API で行う
  - `agents-sync --stage kc_import` が用語集の用語（名前と説明）を読み、別のエージェント `dbt-gcp-<構成>-kci` の `glossary_terms` に写す。全構成に同じ用語を全部写す
  - 定義の置き場は Knowledge Catalog の用語集だけのまま。写すのはエージェントを揃えるときだけで、`gemini-run` は流す前に、エージェントの用語が用語集と同じかを確かめる
  - `kc_off` / `kc_on` のエージェント（`dbt-gcp-<構成>`）には用語を入れない
- `gemini-run` は流す前に Knowledge Catalog の状態を読み、段階と合わなければ1件も流さずに止める（`harness.yaml` の `knowledge_catalog`。Terraform の値と揃える）
  - `kc_off`: dbt の entry group（既定 `us` の `dbt-metadata-ingestion`）にエントリがない、かつ業務用語集（既定 `dbt-gcp-business`）がない
  - `kc_on` / `kc_import`: どちらもある
  - 見えた状態は生の応答（`knowledge_catalog`）に残す

### 取り違えを防ぐしかけ

- エージェントの datasource には、その構成の公開層（`harness.yaml` の `tables` / `property_graphs`）だけを入れる。C0 には Graph を入れない。用語集（`glossary_terms`。`kc_import` のエージェントだけ、Knowledge Catalog から写す）・例のクエリ・検索範囲（`search_scope`）は入れない
- `gemini-run` は流す前に各エージェントの published context を読み、`harness.yaml` と違えば止める（`agents-sync` で直す）
- 段階と Knowledge Catalog の状態が合わなければ止める（上）

### 使い方

```sh
# エージェントの定義と chat のリクエストを組んで out/dry-run/ に書くだけ（認証も API も使わない）
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID> --dry-run

# 構成ごとのデータエージェントを作る・直す（何度流してもよい。公開層が空の構成は飛ばす）
uv run dbt-gcp-eval agents-sync --project <PROJECT_ID>

# 段階ごとに、構成 × 問い × 試行を回す（eval.attempts にある試行は飛ばす）
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID> --stage kc_off
#   … ここで業務用語集と dbt のメタデータの取り込みを作る …
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID> --stage kc_on
#   … 用語集を写したエージェント（dbt-gcp-<構成>-kci）を揃えてから …
uv run dbt-gcp-eval agents-sync --project <PROJECT_ID> --stage kc_import
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID> --stage kc_import

# 1構成 × 1問 × 1回だけ
uv run dbt-gcp-eval gemini-run --project <PROJECT_ID> --stage kc_off --config C1 --question K1 --trials 1
```

- gRPC の名前解決（c-ares）が `Could not contact DNS servers` で失敗することがある（OS の名前解決は通る）。そのときは `export GRPC_DNS_RESOLVER=native` で流す

- 設定は `harness.yaml`（ロケーション・エージェントの ID・モデル・課金の上限・試行の数・回す問い・構成ごとの公開層・段階・Knowledge Catalog のリソース）、問いの文は `specs/prompts_ja.yaml`
- 公開層: C0 は Mart だけ、C1・C3・C4 は Mart と Graph、C2 は Graph 3つと履歴 view。Mart は C0・C1・C3・C4 で同じ9テーブル（データセットだけが違う）。会員のテーブルはフェーズ B で足す
- 生の応答（段階・Knowledge Catalog の状態・エージェント・リクエスト・応答のメッセージ・エラー）は `out/<run_id>/<構成>/<問い>/<段階>_<試行>.json` に保存する（git に入れない）。`eval.attempts.source_path` から辿れる
- 応答に `generated_sql` が複数あるときは最後のものを採点する。SQL がない応答は不正解（`SQL がない`）として記録する
- API の呼び出しが失敗した試行は記録しない（次の実行でやり直される）
- 応答のストリームが `timeout_s` + 60 秒で終わらなければ打ち切り、API の失敗として扱う。gRPC の deadline があっても、接続が切れたあとストリームを待ち続けて止まったことがあった（約3時間。cafenoctua/notes#137）
- `--redo` で、`eval.attempts` にある試行も流し直す（問いの文を直したとき）。同じ `attempt_key` の行が増え、集計は `scored_at` が最新の行を使う
  - R2 は `text_user` に「初めて買った注文の次の注文」と「X 自身は除く」が抜けていて、どの構成・段階でも正解と同じ問いにならなかった（X 自身が1位に出た）。直したあと、R2 だけ3段階とも `--redo` で流し直した

### 権限（呼び出す人・`sa-eval`。`IMPERSONATE_SERVICE_ACCOUNT` で impersonate）

| 何をする | ロール |
|---|---|
| エージェントを作る（`agents-sync` の初回） | `roles/geminidataanalytics.dataAgentCreator`（作った人はそのエージェントの `dataAgentOwner` になり、更新と chat もできる） |
| エージェントを直す（`agents-sync`。作った人以外が流すとき） | `roles/geminidataanalytics.dataAgentEditor`（または `dataAgentOwner`） |
| エージェントと chat する（`gemini-run`） | `roles/geminidataanalytics.dataAgentUser`（`dataAgents.get` で中身の確認もする。Owner / Editor に含まれる） |
| Gemini が流すクエリ | 公開層のデータセットへの `roles/bigquery.dataViewer` と、プロジェクトの `roles/bigquery.jobUser`（呼び出した人の権限でクエリが流れる） |
| Knowledge Catalog の状態の確認 | entry group のエントリと業務用語集を読む権限（例: `roles/dataplex.catalogViewer`） |

chat の宛先は `projects/<P>/locations/<location>` なので、`dataAgents.chat` に加えて `locations.chat`（`dataAgentStatelessUser` と `dataAgentCreator` に含まれる）も要るかは未確認。`sa-eval` に付いている `roles/geminidataanalytics.dataAgentStatelessUser` は外さずに残し、最初の1回で確かめる。

## ファイル

| パス | 中身 |
|---|---|
| `src/dbt_gcp_eval/compare.py` | 結果と正解の照合、結果のハッシュ |
| `src/dbt_gcp_eval/sql_metrics.py` | JOIN 数・行数・CTE 数 |
| `src/dbt_gcp_eval/warehouse.py` | BigQuery の interface と本物の実装 |
| `src/dbt_gcp_eval/auth.py` | 認証（ADC のまま、または ADC の人として SA を impersonate） |
| `src/dbt_gcp_eval/scoring.py` | 1回の回答を採点して `eval.attempts` の1行にする。正答率のまとめ |
| `src/dbt_gcp_eval/contamination.py` | 混入（構成の公開層の外の参照）の判定 |
| `src/dbt_gcp_eval/cli.py` | CLI（`init` / `score` / `score-human` / `accuracy` / `agents-sync` / `gemini-run`） |
| `src/dbt_gcp_eval/gemini.py` | データエージェントの組み立て・同期・確認、chat のリクエスト・呼び出し・ループ |
| `src/dbt_gcp_eval/knowledge_catalog.py` | Knowledge Catalog の状態の確認（段階を流してよいか） |
| `specs/questions.yaml` | 問いごとの照合の決めごと |
| `specs/prompts_ja.yaml` | 問いの文（人向けの `text`・Gemini 向けの `text_user`）と結果の列 |
| `harness.yaml` | Gemini の試行の設定。構成の公開層は混入の判定にも使う |
| `ddl/attempts.sql` | `eval.attempts` の DDL |
| `ddl/accuracy.sql` | 正答率の view `eval.accuracy`（混入を除く）の DDL |
| `answers/human/` | 人の回答 SQL |

## フェーズ D（Mart にない指標・切り口のアドホック分析。D1〜D4）

問いが公開層（Mart・Graph）の外に出たときに、構成ごとに「どこまで戻れば解けるか」「Mart に列を足す変更の大きさ」「Gemini がどう振る舞うか」を比べた。

| 問い | 内容 | 列のありか（フェーズ D の前） |
|---|---|---|
| D1 | 流入キャンペーン（traffic_source.name）別の端末数・購入端末数・売上 | GA4 の生データだけ |
| D2 | 商品のバリエーション（item_variant）別の閲覧数・端末数 | GA4 の生データだけ |
| D3 | ランディングページ別のセッション数・1セッションあたりの page_view 数（トップ10） | staging と Raw Vault（C2 の公開層の Graph にも載っている） |
| D4 | 会員ランク別の税額・送料 | 全構成の公開層（Mart の列。Graph のプロパティと Measures にはない） |

回答と試行の番号:

- 人: `answers/human_direct/`（列を足す前。公開層の外から直接読むので D1〜D3 は「混入」になる）を trial 1、`answers/human_mart/`（列を足した後）を trial 2 として採点した
- Gemini（kc_import）: trial 1〜3 が列を足す前、trial 4〜6 が列を足した後
- 公開層を広げる（Vault・staging もエージェントに渡す）比較は、公開範囲の方針に反するので行っていない

列を足した変更（staging → Raw Vault → Mart / C2 の公開 view → Graph）:

| 構成 | 変更ファイル | 変更行数 | ほかに要ったもの |
|---|---|---|---|
| C0 | 7 | 39 | staging 3つと fct 2つの作り直し |
| C1 | 8 | 42 | C0 と同じ + Graph の再生成（gen_graph） |
| C4 | 10 | 60 | C1 の変更 + C4 の YAML（contract）と Graph |
| C2 | 10 | 45 | Raw Vault の nh_link 2つの全件の作り直し（--full-refresh。stage の view を先に作り直す） |

4構成とも staging（4ファイル・19行）を共有している。

結果（正解数 / 試行数）:

| 問い | 回答者 | 状態 | C0 | C1 | C2 | C4 |
|---|---|---|---|---|---|---|
| D1 | Gemini | 足す前 | 0/3 | 0/3 | 0/3 | 0/3 |
| D1 | Gemini | 足した後 | 3/3 | 3/3 | 3/3 | 3/3 |
| D2 | Gemini | 足す前 | 0/3 | 0/3 | 0/3 | 0/3 |
| D2 | Gemini | 足した後 | 3/3 | 3/3 | 3/3 | 3/3 |
| D3 | Gemini | 足す前 | 0/3 | 0/3 | 2/3 | 0/3 |
| D3 | Gemini | 足した後 | 0/3 | 0/3 | 1/3 | 0/3 |
| D4 | Gemini | 足す前・後 | 6/6 | 6/6 | 6/6 | 6/6 |
| 全部 | 人 | 足す前・後 | 8/8 | 8/8 | 8/8 | 8/8 |

- 足す前の「0」は全部、SQL を書かずに「その列がないので集計できない」と答え、近い列（traffic_source・カテゴリなど）での集計を提案したもの。近い列で代用して誤答した試行はなかった
- D3 は C2 だけが足す前から解けた。C2 は Raw Vault の GA4 イベント（page_location を持つ）を公開層の Graph に載せているため
- D3 の外れ（足した後）は全部、page_view のないセッション（landing_page が NULL）を除かず、NULL の行が4位に入ったもの。ユーザー向けの問いの文（text_user）にこの除外を書いていないので、構成の差ではなく問いの文の不備とみなす
- 人が公開層の外から直接解くと、スキャン量は 170〜480 MB（GA4 の生データ・staging・Vault）。列を足した後は C0・C1・C4 が 1〜57 MB、C2 が 18〜599 MB

## フェーズ E: 機能別のバリアント（cafenoctua/notes#155）

1つの要因だけを変えたデータエージェント（バリアント）を `specs/phase_e.yaml` に書き、実験ごとに流す。

```bash
uv run dbt-gcp-eval phase-e-glossary            # 用語集を specs/glossary_terms.yaml に書き出す（定義の文。置き場を変えても同じ文）
uv run dbt-gcp-eval phase-e --experiment E1     # 実験のバリアント × 問い × 試行（eval.attempts にある試行は飛ばす。429 は待ってやり直す）
```

- 正解と材料: `scripts/data/80_truth_phase_e1.sql`（F1〜F6）、`81_phase_e5_staging.sql`（staging の写し）、`82_truth_phase_e2.sql`（H1〜H6）、
  `83_phase_e4_decoys.sql`（囮の view 90個）、`84_truth_phase_e6.sql`（P1〜P3）
- F・H・P の問いは、調べたい機能以外の影響を消すため、業務の定義を問いの文に書く
