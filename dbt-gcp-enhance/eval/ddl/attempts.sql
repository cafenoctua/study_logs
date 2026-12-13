-- 採点の記録 eval.attempts（U1 notes#131）。1回の回答 = 1行
-- uv run dbt-gcp-eval init --project <PROJECT_ID> で流す（何度流してもよい。あとから足した列は ALTER で足す）
-- eval データセットは Terraform が作る。ここではテーブルだけを作る
CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.eval.attempts` (
  attempt_key STRING NOT NULL OPTIONS (description = '構成/問い/回答者/段階/試行。再採点すると同じ値の行が増える（集計では scored_at の最新を使う）'),
  run_id STRING OPTIONS (description = '一度の実行（CLI の呼び出し・ループ）の ID'),
  scored_at TIMESTAMP NOT NULL OPTIONS (description = '採点した時刻（UTC）'),
  config STRING NOT NULL OPTIONS (description = '構成 C0〜C4'),
  question_id STRING NOT NULL OPTIONS (description = '問い K1〜R2'),
  trial INT64 NOT NULL OPTIONS (description = '試行の番号（1始まり）'),
  context_stage STRING NOT NULL OPTIONS (description = 'Gemini の段階 kc_off（Knowledge Catalog なし）/ kc_on（あり。列への紐づけだけ）/ kc_import（あり。用語集をエージェントに取り込む）。人と mf は n/a'),
  answerer STRING NOT NULL OPTIONS (description = '回答者 human / mf / gemini'),
  sql_text STRING OPTIONS (description = '回答の SQL（受け取ったまま）'),
  sql_sha256 STRING OPTIONS (description = 'sql_text の SHA-256'),
  correct BOOL NOT NULL OPTIONS (description = '正解と一致したか'),
  reason STRING OPTIONS (description = '判定の理由（ok / どこが違ったか / 失敗の理由）'),
  error STRING OPTIONS (description = 'クエリの実行エラー'),
  line_count INT64 OPTIONS (description = '空行・コメント行を除いた行数'),
  join_count INT64 OPTIONS (description = 'JOIN 句の数（sqlglot。読めないときは NULL）'),
  cte_count INT64 OPTIONS (description = 'CTE の数（sqlglot。読めないときは NULL）'),
  parse_error STRING OPTIONS (description = 'sqlglot が読めなかった理由'),
  bytes_processed INT64 OPTIONS (description = 'ジョブの total_bytes_processed'),
  bytes_billed INT64 OPTIONS (description = 'ジョブの total_bytes_billed'),
  slot_ms INT64 OPTIONS (description = 'ジョブの slot_millis'),
  job_id STRING OPTIONS (description = '回答の SQL を流したジョブ'),
  result_row_count INT64 OPTIONS (description = '回答の結果の行数'),
  result_hash STRING OPTIONS (description = '回答の結果のハッシュ（列名は小文字・列順と行順によらない）'),
  spec_version INT64 OPTIONS (description = 'specs/questions.yaml の version'),
  source_path STRING OPTIONS (description = 'SQL の出どころ（回答ファイル・Gemini の生の応答）'),
  contaminated BOOL OPTIONS (description = '構成の公開層（harness.yaml）の外を参照したか。正答率の集計から外す。NULL = 公開層が未設定で判定できない'),
  contamination_refs ARRAY<STRING> OPTIONS (description = '公開層の外の参照（table:… / graph:… / feature:GRAPH_TABLE など）')
)
CLUSTER BY config, question_id, answerer
OPTIONS (description = '採点の記録（dbt-gcp-enhance/eval）');

-- 混入の判定（notes#131 のあとで足した列）。前からあるテーブルに足す
ALTER TABLE `${PROJECT_ID}.eval.attempts`
  ADD COLUMN IF NOT EXISTS contaminated BOOL OPTIONS (description = '構成の公開層（harness.yaml）の外を参照したか。正答率の集計から外す。NULL = 公開層が未設定で判定できない'),
  ADD COLUMN IF NOT EXISTS contamination_refs ARRAY<STRING> OPTIONS (description = '公開層の外の参照（table:… / graph:… / feature:GRAPH_TABLE など）');
