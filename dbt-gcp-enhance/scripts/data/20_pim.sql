-- PIM（商品マスタと履歴）を作る（notes#118）
-- 罠
--   価格改定:       pim_price_change_rate の商品が、2020-11-15〜2021-01-15 のどこかで価格を 0.8 / 0.9 / 1.1 / 1.2 倍にする
--   カテゴリ付け替え: pim_category_change_rate の商品が、2020-11-08〜2021-01-24 のどこかで別のカテゴリに移る
--   あとから届く訂正: pim_late_correction_rate の商品で、履歴の1行が誤った値で届き、あとから訂正の行が届く
--                     誤り = 価格の桁ずれ（10倍）か、別のカテゴリ。訂正は 2020-11-01 以降、7〜60日後に届く
-- 時刻はすべて America/Los_Angeles の0時（GA4 の event_date と同じ日付の切り方）
-- 金額は NUMERIC（USD、小数2桁）

-- 正解の履歴（誤りの行と訂正の行も含む。フラグで区別する）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_pim_history` AS
WITH params AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
categories AS (
  SELECT ARRAY_AGG(DISTINCT item_category ORDER BY item_category) AS all_categories
  FROM `${PROJECT_ID}.truth.gen_ga4_items`
  WHERE NOT is_fallback_category
),
draws AS (
  SELECT
    i.item_id AS product_id,
    i.item_category AS category0,
    CAST(ROUND(i.base_price, 2) AS NUMERIC) AS price0,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_price_change|', i.item_id)), 1000000)) / 1000000 AS u_price_change,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_price_date|', i.item_id)), 1000000)) / 1000000 AS u_price_date,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_price_factor|', i.item_id)), 1000000)) / 1000000 AS u_price_factor,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_category_change|', i.item_id)), 1000000)) / 1000000 AS u_category_change,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_category_date|', i.item_id)), 1000000)) / 1000000 AS u_category_date,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_category_pick|', i.item_id)), 1000000)) AS k_category_pick,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_correction|', i.item_id)), 1000000)) / 1000000 AS u_correction,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_correction_pick|', i.item_id)), 1000000)) AS k_correction_pick,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_correction_kind|', i.item_id)), 1000000)) / 1000000 AS u_correction_kind,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_correction_delay|', i.item_id)), 1000000)) / 1000000 AS u_correction_delay,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|pim_wrong_category_pick|', i.item_id)), 1000000)) AS k_wrong_category_pick,
    p.pim_price_change_rate,
    p.pim_category_change_rate,
    p.pim_late_correction_rate
  FROM `${PROJECT_ID}.truth.gen_ga4_items` AS i
  CROSS JOIN params AS p
),
plan AS (
  SELECT
    d.*,
    cat.all_categories,
    ARRAY(SELECT c FROM UNNEST(cat.all_categories) AS c WHERE c != d.category0 ORDER BY c) AS other_categories,
    d.u_price_change < d.pim_price_change_rate AS has_price_change,
    TIMESTAMP(DATE_ADD(DATE '2020-11-15', INTERVAL CAST(FLOOR(d.u_price_date * 62) AS INT64) DAY), 'America/Los_Angeles') AS price_changed_at,
    ROUND(d.price0 * CASE CAST(FLOOR(d.u_price_factor * 4) AS INT64)
      WHEN 0 THEN NUMERIC '0.8' WHEN 1 THEN NUMERIC '0.9' WHEN 2 THEN NUMERIC '1.1' ELSE NUMERIC '1.2' END, 2) AS price1,
    TIMESTAMP(DATE_ADD(DATE '2020-11-08', INTERVAL CAST(FLOOR(d.u_category_date * 78) AS INT64) DAY), 'America/Los_Angeles') AS category_changed_at
  FROM draws AS d
  CROSS JOIN categories AS cat
),
plan2 AS (
  SELECT
    *,
    u_category_change < pim_category_change_rate AND ARRAY_LENGTH(other_categories) > 0 AS has_category_change,
    other_categories[SAFE_OFFSET(MOD(k_category_pick, GREATEST(ARRAY_LENGTH(other_categories), 1)))] AS category1
  FROM plan
),
change_points AS (
  SELECT DISTINCT product_id, valid_from
  FROM plan2, UNNEST([
    TIMESTAMP('2020-01-01', 'America/Los_Angeles'),
    IF(has_price_change, price_changed_at, NULL),
    IF(has_category_change, category_changed_at, NULL)
  ]) AS valid_from
  WHERE valid_from IS NOT NULL
),
true_versions AS (
  SELECT
    cp.product_id,
    ROW_NUMBER() OVER w AS version_no,
    COUNT(*) OVER (PARTITION BY cp.product_id) AS n_versions,
    cp.valid_from,
    LEAD(cp.valid_from) OVER w AS valid_to,
    IF(pl.has_price_change AND cp.valid_from >= pl.price_changed_at, pl.price1, pl.price0) AS list_price,
    IF(pl.has_category_change AND cp.valid_from >= pl.category_changed_at, pl.category1, pl.category0) AS category,
    pl.u_correction < pl.pim_late_correction_rate AS product_has_correction,
    pl.k_correction_pick,
    pl.u_correction_kind,
    pl.u_correction_delay,
    pl.k_wrong_category_pick,
    pl.all_categories
  FROM change_points AS cp
  JOIN plan2 AS pl USING (product_id)
  WINDOW w AS (PARTITION BY cp.product_id ORDER BY cp.valid_from)
),
flagged AS (
  SELECT
    * EXCEPT (all_categories),
    product_has_correction AND version_no = MOD(k_correction_pick, n_versions) + 1 AS is_corrected_version,
    ARRAY(SELECT c FROM UNNEST(all_categories) AS c WHERE c != category ORDER BY c) AS wrong_category_candidates,
    TIMESTAMP_ADD(
      GREATEST(valid_from, TIMESTAMP('2020-11-01', 'America/Los_Angeles')),
      INTERVAL CAST(7 + FLOOR(u_correction_delay * 54) AS INT64) DAY
    ) AS correction_recorded_at
  FROM true_versions
),
flagged2 AS (
  SELECT
    *,
    -- 別のカテゴリの候補がなければ価格の誤りにする
    IF(u_correction_kind < 0.5 OR ARRAY_LENGTH(wrong_category_candidates) = 0, 'price', 'category') AS correction_kind,
    wrong_category_candidates[SAFE_OFFSET(MOD(k_wrong_category_pick, GREATEST(ARRAY_LENGTH(wrong_category_candidates), 1)))] AS wrong_category
  FROM flagged
)
-- 正しい版（訂正された版は、訂正が届いた時刻を recorded_at にする）
SELECT
  product_id,
  version_no,
  valid_from,
  valid_to,
  list_price,
  category,
  IF(is_corrected_version, correction_recorded_at, valid_from) AS recorded_at,
  TRUE AS is_true_version,
  FALSE AS is_erroneous,
  is_corrected_version AS is_correction,
  IF(is_corrected_version, correction_kind, NULL) AS correction_kind
FROM flagged2
UNION ALL
-- 先に届いた誤りの版（同じ有効期間で、値だけ違う）
SELECT
  product_id,
  version_no,
  valid_from,
  valid_to,
  IF(correction_kind = 'price', ROUND(list_price * 10, 2), list_price) AS list_price,
  IF(correction_kind = 'category', wrong_category, category) AS category,
  valid_from AS recorded_at,
  FALSE AS is_true_version,
  TRUE AS is_erroneous,
  FALSE AS is_correction,
  correction_kind
FROM flagged2
WHERE is_corrected_version;

-- src: 商品の履歴（届いた行をそのまま積んだもの。訂正の前後が両方ある）
CREATE OR REPLACE TABLE `${PROJECT_ID}.src.pim_product_history` AS
SELECT
  product_id,
  list_price,
  category,
  valid_from,
  valid_to,
  recorded_at
FROM `${PROJECT_ID}.truth.gen_pim_history`;

-- src: 商品の現在の状態（最新の版。訂正済み）
CREATE OR REPLACE TABLE `${PROJECT_ID}.src.pim_products` AS
WITH latest AS (
  SELECT product_id, list_price, category
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_true_version AND valid_to IS NULL
),
updated AS (
  SELECT product_id, MAX(recorded_at) AS updated_at
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  GROUP BY product_id
)
SELECT
  i.item_id AS product_id,
  i.item_name AS product_name,
  l.category,
  l.list_price,
  u.updated_at
FROM `${PROJECT_ID}.truth.gen_ga4_items` AS i
JOIN latest AS l ON l.product_id = i.item_id
JOIN updated AS u ON u.product_id = i.item_id;
