-- ダミーソースの検査（notes#117〜#119 の完了条件）。読むだけで何も作らない
--   1. キーの一意性など。1つでも崩れていたら ERROR で止まる
--   2. 罠ごとの割合（パラメータと実際の値）
--   3. テーブルごとの指紋。2回流して同じ値なら、再実行で同じデータになっている

-- 1. 一意性と参照の整合
WITH checks AS (
  SELECT 'gen_oms_orders.order_id is unique' AS check_name, COUNT(*) - COUNT(DISTINCT order_id) AS violations
  FROM `${PROJECT_ID}.truth.gen_oms_orders`
  UNION ALL
  SELECT 'unmeasured order_id does not collide with GA4 transaction_id', COUNT(*)
  FROM `${PROJECT_ID}.truth.gen_oms_orders` AS o
  JOIN `${PROJECT_ID}.truth.gen_ga4_transactions` AS t ON t.transaction_id = o.order_id
  WHERE NOT o.is_measured_in_ga4
  UNION ALL
  SELECT 'oms_order_lines (order_id, line_number) is unique', COUNT(*) - COUNT(DISTINCT FORMAT('%s|%d', order_id, line_number))
  FROM `${PROJECT_ID}.src.oms_order_lines`
  UNION ALL
  SELECT 'every OMS order has lines', COUNT(*)
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  WHERE o.order_id NOT IN (SELECT order_id FROM `${PROJECT_ID}.src.oms_order_lines`)
  UNION ALL
  SELECT 'every OMS line has a price', COUNTIF(unit_price IS NULL)
  FROM `${PROJECT_ID}.src.oms_order_lines`
  UNION ALL
  SELECT 'return quantity does not exceed line quantity', COUNT(*)
  FROM `${PROJECT_ID}.src.oms_returns` AS r
  JOIN `${PROJECT_ID}.src.oms_order_lines` AS l USING (order_id, line_number)
  WHERE r.return_quantity > l.quantity
  UNION ALL
  SELECT 'pim_products.product_id is unique', COUNT(*) - COUNT(DISTINCT product_id)
  FROM `${PROJECT_ID}.src.pim_products`
  UNION ALL
  SELECT 'pim true versions are unique per (product_id, valid_from)', COUNT(*) - COUNT(DISTINCT FORMAT('%s|%t', product_id, valid_from))
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_true_version
  UNION ALL
  SELECT 'crm member_id belongs to one person', COUNT(*)
  FROM (
    SELECT member_id FROM `${PROJECT_ID}.truth.gen_crm_members`
    GROUP BY member_id HAVING COUNT(*) > 1
  )
  UNION ALL
  SELECT 'crm (member_id, user_pseudo_id) is unique', COUNT(*) - COUNT(DISTINCT FORMAT('%s|%s', member_id, user_pseudo_id))
  FROM `${PROJECT_ID}.truth.gen_crm_member_devices`
  UNION ALL
  SELECT 'crm device belongs to one person', COUNT(*)
  FROM (
    SELECT user_pseudo_id FROM `${PROJECT_ID}.truth.gen_crm_member_devices`
    GROUP BY user_pseudo_id HAVING COUNT(DISTINCT person_id) > 1
  )
)
SELECT
  check_name,
  violations,
  IF(violations = 0, 'ok', ERROR(CONCAT('check failed: ', check_name))) AS result
FROM checks
ORDER BY check_name;

-- 2. 罠ごとの割合
WITH p AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
crm_primary AS (
  SELECT * FROM `${PROJECT_ID}.truth.gen_crm_member_devices` WHERE is_primary_member
),
crm_persons AS (
  SELECT person_id, LOGICAL_OR(NOT is_primary_member) AS has_duplicate
  FROM `${PROJECT_ID}.truth.gen_crm_members`
  GROUP BY person_id
),
orders AS (
  SELECT * FROM `${PROJECT_ID}.truth.gen_oms_orders`
),
returned_orders AS (
  SELECT DISTINCT order_id FROM `${PROJECT_ID}.truth.gen_oms_returns`
),
pim_true AS (
  SELECT
    product_id,
    list_price != LAG(list_price) OVER w AS price_changed,
    category != LAG(category) OVER w AS category_changed
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_true_version
  WINDOW w AS (PARTITION BY product_id ORDER BY valid_from)
),
pim_products AS (
  SELECT
    h.product_id,
    LOGICAL_OR(COALESCE(t.price_changed, FALSE)) AS has_price_change,
    LOGICAL_OR(COALESCE(t.category_changed, FALSE)) AS has_category_change
  FROM pim_true AS t
  JOIN (SELECT DISTINCT product_id FROM `${PROJECT_ID}.truth.gen_pim_history`) AS h USING (product_id)
  GROUP BY h.product_id
),
pim_corrected AS (
  SELECT COUNT(DISTINCT product_id) AS n
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_erroneous
),
rates AS (
  SELECT 'crm_member_rate' AS param, (SELECT crm_member_rate FROM p) AS expected,
    (SELECT COUNT(DISTINCT user_pseudo_id) FROM crm_primary) AS numerator,
    (SELECT COUNT(*) FROM `${PROJECT_ID}.truth.gen_ga4_users`) AS denominator
  UNION ALL
  SELECT 'crm_avg_devices_per_member', (SELECT crm_avg_devices_per_member FROM p),
    (SELECT COUNT(*) FROM crm_primary),
    (SELECT COUNT(*) FROM crm_persons)
  UNION ALL
  SELECT 'crm_duplicate_member_rate', (SELECT crm_duplicate_member_rate FROM p),
    (SELECT COUNTIF(has_duplicate) FROM crm_persons),
    (SELECT COUNT(*) FROM crm_persons)
  UNION ALL
  SELECT 'crm_late_link_rate', (SELECT crm_late_link_rate FROM p),
    (SELECT COUNTIF(is_late_link) FROM crm_primary),
    (SELECT COUNT(*) FROM crm_primary)
  UNION ALL
  SELECT 'oms_unmeasured_rate', (SELECT oms_unmeasured_rate FROM p),
    (SELECT COUNTIF(in_oms AND NOT is_measured_in_ga4) FROM orders),
    (SELECT COUNTIF(in_oms) FROM orders)
  UNION ALL
  SELECT 'oms_test_order_rate', (SELECT oms_test_order_rate FROM p),
    (SELECT COUNTIF(is_test) FROM orders WHERE is_measured_in_ga4),
    (SELECT COUNTIF(is_measured_in_ga4) FROM orders)
  UNION ALL
  SELECT 'oms_partial_return_rate', (SELECT oms_partial_return_rate FROM p),
    (SELECT COUNT(*) FROM returned_orders),
    (SELECT COUNTIF(in_oms AND order_status = 'completed') FROM orders)
  UNION ALL
  SELECT 'oms_amount_mismatch_rate', (SELECT oms_amount_mismatch_rate FROM p),
    (SELECT COUNTIF(has_amount_mismatch) FROM orders),
    (SELECT COUNTIF(in_oms) FROM orders)
  UNION ALL
  SELECT 'pim_price_change_rate', (SELECT pim_price_change_rate FROM p),
    (SELECT COUNTIF(has_price_change) FROM pim_products),
    (SELECT COUNT(*) FROM pim_products)
  UNION ALL
  SELECT 'pim_category_change_rate', (SELECT pim_category_change_rate FROM p),
    (SELECT COUNTIF(has_category_change) FROM pim_products),
    (SELECT COUNT(*) FROM pim_products)
  UNION ALL
  SELECT 'pim_late_correction_rate', (SELECT pim_late_correction_rate FROM p),
    (SELECT n FROM pim_corrected),
    (SELECT COUNT(*) FROM pim_products)
)
SELECT
  param,
  expected,
  ROUND(SAFE_DIVIDE(numerator, denominator), 4) AS actual,
  numerator,
  denominator
FROM rates
ORDER BY param;

-- 3. テーブルごとの指紋（行の順序によらない）
SELECT 'src.trap_params' AS table_name, COUNT(*) AS n_rows, BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) AS fingerprint FROM `${PROJECT_ID}.src.trap_params` AS t
UNION ALL SELECT 'src.pim_products', COUNT(*), BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) FROM `${PROJECT_ID}.src.pim_products` AS t
UNION ALL SELECT 'src.pim_product_history', COUNT(*), BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) FROM `${PROJECT_ID}.src.pim_product_history` AS t
UNION ALL SELECT 'src.oms_orders', COUNT(*), BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) FROM `${PROJECT_ID}.src.oms_orders` AS t
UNION ALL SELECT 'src.oms_order_lines', COUNT(*), BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) FROM `${PROJECT_ID}.src.oms_order_lines` AS t
UNION ALL SELECT 'src.oms_returns', COUNT(*), BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) FROM `${PROJECT_ID}.src.oms_returns` AS t
UNION ALL SELECT 'truth.gen_crm_members', COUNT(*), BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) FROM `${PROJECT_ID}.truth.gen_crm_members` AS t
UNION ALL SELECT 'truth.gen_crm_member_devices', COUNT(*), BIT_XOR(FARM_FINGERPRINT(TO_JSON_STRING(t))) FROM `${PROJECT_ID}.truth.gen_crm_member_devices` AS t
ORDER BY table_name;
