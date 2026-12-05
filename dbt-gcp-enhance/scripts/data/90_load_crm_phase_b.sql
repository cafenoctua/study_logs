-- フェーズ B: CRM を src に投入する（notes#119）
-- 引数なしの run.py では流れない。フェーズ A の計測が終わってから明示して流す
--   python3 run.py --project <PROJECT_ID> 90_load_crm_phase_b.sql
-- 正解のフラグ（person_id・is_primary_member・is_late_link など）は src に出さない

CREATE OR REPLACE TABLE `${PROJECT_ID}.src.crm_members` AS
SELECT
  member_id,
  email_hash,
  member_rank,
  registered_at
FROM `${PROJECT_ID}.truth.gen_crm_members`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.src.crm_member_devices` AS
SELECT
  member_id,
  user_pseudo_id,
  linked_at
FROM `${PROJECT_ID}.truth.gen_crm_member_devices`;
