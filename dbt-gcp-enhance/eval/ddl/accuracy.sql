-- 正答率の集計 eval.accuracy（U1 notes#131）
-- uv run dbt-gcp-eval init --project <PROJECT_ID> で作る（何度流してもよい）
-- - 同じ attempt_key を採点し直した行は、scored_at が最新の行だけを使う
-- - 混入（contaminated = TRUE。構成の公開層の外を参照した回答）は正答率の分母からも外し、件数だけ出す
-- - contaminated が NULL（公開層が未設定で判定できない）の行は分母に入れ、件数を別に出す
CREATE OR REPLACE VIEW `${PROJECT_ID}.eval.accuracy`
OPTIONS (description = '構成 × 問い × 回答者 × 段階の正答率（混入を除く。dbt-gcp-enhance/eval）')
AS
WITH latest AS (
  SELECT * EXCEPT (rn)
  FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY attempt_key ORDER BY scored_at DESC) AS rn
    FROM `${PROJECT_ID}.eval.attempts`
  )
  WHERE rn = 1
)
SELECT
  config,
  question_id,
  answerer,
  context_stage,
  COUNT(*) AS attempts,
  COUNTIF(contaminated IS TRUE) AS contaminated,
  COUNTIF(contaminated IS NULL) AS contamination_unknown,
  COUNTIF(contaminated IS NOT TRUE) AS scored,
  COUNTIF(contaminated IS NOT TRUE AND correct) AS correct,
  SAFE_DIVIDE(COUNTIF(contaminated IS NOT TRUE AND correct), COUNTIF(contaminated IS NOT TRUE)) AS accuracy
FROM latest
GROUP BY config, question_id, answerer, context_stage;
