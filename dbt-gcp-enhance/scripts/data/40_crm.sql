-- CRM（会員・端末）を作る（notes#119）
-- フェーズ A では src に置かない。ここでは truth に正解つきで作るだけ
-- フェーズ B で 90_load_crm_phase_b.sql を流すと、src.crm_members / src.crm_member_devices ができる
-- 罠
--   会員の割合:         user_pseudo_id の crm_member_rate が、どこかの会員の端末
--   複数端末:           端末を hash 順に並べ、1 / crm_avg_devices_per_member の確率で「新しい人物」を始める（人物あたり平均 crm_avg_devices_per_member 台）
--   同じ人物の2会員 ID: 人物の crm_duplicate_member_rate が、あとから2つ目の会員 ID を作る
--                       2つ目の ID も人物の最初の端末に紐づく（同じ端末が2会員に紐づく）。email_hash は同じ
--   あとから判明する紐づけ: 紐づけの crm_late_link_rate は、linked_at がその端末の最後のイベントの 1〜14 日後
--                       それ以外は、端末の最初のイベントの時刻
-- 人物のランクは、最初に登録した会員 ID（is_primary）のランクとする

-- 端末ごとの抽選と、人物への割り当て
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_crm_member_devices` AS
WITH params AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
devices AS (
  SELECT
    u.user_pseudo_id,
    u.first_seen_at,
    u.last_seen_at,
    p.hash_salt,
    FARM_FINGERPRINT(CONCAT(p.hash_salt, '|crm_order|', u.user_pseudo_id)) AS sort_key,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|crm_new_person|', u.user_pseudo_id)), 1000000)) / 1000000
      < 1 / p.crm_avg_devices_per_member AS starts_person,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|crm_late_link|', u.user_pseudo_id)), 1000000)) / 1000000
      < p.crm_late_link_rate AS is_late_link,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|crm_late_delay|', u.user_pseudo_id)), 1000000)) / 1000000 AS u_late_delay
  FROM `${PROJECT_ID}.truth.gen_ga4_users` AS u
  CROSS JOIN params AS p
  WHERE ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|crm_member|', u.user_pseudo_id)), 1000000)) / 1000000
    < p.crm_member_rate
),
grouped AS (
  SELECT
    *,
    SUM(IF(starts_person, 1, 0)) OVER (ORDER BY sort_key, user_pseudo_id ROWS UNBOUNDED PRECEDING) AS person_seq
  FROM devices
),
with_person AS (
  SELECT
    *,
    FORMAT('P%08d', person_seq) AS person_id
  FROM grouped
),
persons AS (
  SELECT
    person_id,
    ANY_VALUE(hash_salt) AS hash_salt,
    MIN(first_seen_at) AS registered_at,
    ARRAY_AGG(user_pseudo_id ORDER BY first_seen_at, user_pseudo_id LIMIT 1)[OFFSET(0)] AS first_device
  FROM with_person
  GROUP BY person_id
),
person_draws AS (
  SELECT
    pr.*,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(pr.hash_salt, '|crm_duplicate|', pr.person_id)), 1000000)) / 1000000
      < p.crm_duplicate_member_rate AS has_duplicate,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(pr.hash_salt, '|crm_duplicate_delay|', pr.person_id)), 1000000)) / 1000000 AS u_dup_delay
  FROM persons AS pr
  CROSS JOIN params AS p
)
-- 最初の会員 ID と各端末の紐づけ
SELECT
  CONCAT('M', UPPER(SUBSTR(TO_HEX(SHA256(CONCAT(d.hash_salt, '|member|', d.person_id))), 1, 10))) AS member_id,
  d.person_id,
  d.user_pseudo_id,
  IF(d.is_late_link,
    TIMESTAMP_ADD(d.last_seen_at, INTERVAL CAST(1 + FLOOR(d.u_late_delay * 14) AS INT64) DAY),
    d.first_seen_at) AS linked_at,
  TRUE AS is_primary_member,
  d.is_late_link,
  FALSE AS is_duplicate_member_link
FROM with_person AS d
UNION ALL
-- 2つ目の会員 ID と、人物の最初の端末の紐づけ（登録は最初の ID の 10〜60 日後）
SELECT
  CONCAT('M', UPPER(SUBSTR(TO_HEX(SHA256(CONCAT(pd.hash_salt, '|member_dup|', pd.person_id))), 1, 10))) AS member_id,
  pd.person_id,
  pd.first_device AS user_pseudo_id,
  TIMESTAMP_ADD(pd.registered_at, INTERVAL CAST(10 + FLOOR(pd.u_dup_delay * 51) AS INT64) DAY) AS linked_at,
  FALSE AS is_primary_member,
  FALSE AS is_late_link,
  TRUE AS is_duplicate_member_link
FROM person_draws AS pd
WHERE pd.has_duplicate;

-- 会員（1人物に1〜2行）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_crm_members` AS
WITH params AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
members AS (
  SELECT
    member_id,
    person_id,
    is_primary_member,
    MIN(linked_at) AS first_linked_at
  FROM `${PROJECT_ID}.truth.gen_crm_member_devices`
  GROUP BY member_id, person_id, is_primary_member
),
person_first_seen AS (
  SELECT d.person_id, MIN(u.first_seen_at) AS first_seen_at
  FROM `${PROJECT_ID}.truth.gen_crm_member_devices` AS d
  JOIN `${PROJECT_ID}.truth.gen_ga4_users` AS u USING (user_pseudo_id)
  WHERE d.is_primary_member
  GROUP BY d.person_id
),
ranked AS (
  SELECT
    m.member_id,
    m.person_id,
    m.is_primary_member,
    -- 最初の ID は人物の端末を最初に見た時刻、2つ目の ID は端末に紐づいた時刻を登録日時にする
    IF(m.is_primary_member, f.first_seen_at, m.first_linked_at) AS registered_at,
    TO_HEX(SHA256(CONCAT(p.hash_salt, '|email|', m.person_id))) AS email_hash,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|crm_rank|', m.member_id)), 1000000)) / 1000000 AS u_rank
  FROM members AS m
  JOIN person_first_seen AS f USING (person_id)
  CROSS JOIN params AS p
)
SELECT
  member_id,
  person_id,
  is_primary_member,
  email_hash,
  -- bronze 50% / silver 30% / gold 15% / platinum 5%
  CASE
    WHEN u_rank < 0.50 THEN 'bronze'
    WHEN u_rank < 0.80 THEN 'silver'
    WHEN u_rank < 0.95 THEN 'gold'
    ELSE 'platinum'
  END AS member_rank,
  registered_at
FROM ranked;
