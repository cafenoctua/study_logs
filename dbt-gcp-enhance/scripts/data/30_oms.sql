-- OMS（受注・明細・返品）を作る（notes#117）
-- 売上の正は OMS。GA4 の transaction_id = OMS の order_id で突き合わせられる
-- 罠
--   テスト注文:   GA4 の取引の oms_test_order_rate。半分は OMS にない（GA4 にだけある）、半分は OMS で cancelled
--   計測漏れ:     OMS の注文の oms_unmeasured_rate が GA4 にない。GA4 の取引を雛形に、1〜3日ずらした別の注文を作る
--   部分返品:     有効な注文の oms_partial_return_rate で、明細の1行の一部（または全部）が返品される
--   金額差:       OMS の注文の oms_amount_mismatch_rate に送料と税がのり、total_amount が GA4 の金額とずれる
-- 明細の単価は、注文した時点の PIM の正しい価格（truth.gen_pim_history の正しい版）
-- ga_client_id = GA4 の user_pseudo_id（注文時に OMS に保存された GA の client id という想定）

-- 正解の注文（GA4 にだけあるテスト注文も in_oms = FALSE で含める）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_oms_orders` AS
WITH params AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
tx AS (
  SELECT
    t.transaction_id,
    t.user_pseudo_id,
    t.purchased_at,
    t.purchase_date,
    p.hash_salt,
    p.oms_test_order_rate,
    p.oms_unmeasured_rate,
    p.oms_amount_mismatch_rate,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_test|', t.transaction_id)), 1000000)) / 1000000 AS u_test,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_test_kind|', t.transaction_id)), 1000000)) / 1000000 AS u_test_kind,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_unmeasured|', t.transaction_id)), 1000000)) / 1000000 AS u_unmeasured,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_unmeasured_shift|', t.transaction_id)), 1000000)) / 1000000 AS u_shift,
    -- 計測漏れの注文 ID は 9 桁の数字（GA4 の ID とぶつからないことは 45_check_sources.sql で確かめる）
    CAST(900000000 + ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_unmeasured_id|', t.transaction_id)), 100000000)) AS STRING) AS unmeasured_order_id
  FROM `${PROJECT_ID}.truth.gen_ga4_transactions` AS t
  CROSS JOIN params AS p
),
flags AS (
  SELECT
    *,
    u_test < oms_test_order_rate AS is_test,
    IF(u_test < oms_test_order_rate, IF(u_test_kind < 0.5, 'ga4_only', 'cancelled_in_oms'), NULL) AS test_kind,
    -- OMS の注文に占める割合が oms_unmeasured_rate になるよう、雛形を r / (1 - r) で選ぶ
    u_test >= oms_test_order_rate AND u_unmeasured < oms_unmeasured_rate / (1 - oms_unmeasured_rate) AS spawns_unmeasured,
    CAST(1 + FLOOR(u_shift * 3) AS INT64) AS shift_days
  FROM tx
),
measured AS (
  SELECT
    transaction_id AS order_id,
    transaction_id AS ga4_transaction_id,
    CAST(NULL AS STRING) AS template_transaction_id,
    user_pseudo_id AS ga_client_id,
    purchased_at AS ordered_at,
    purchase_date AS order_date,
    TRUE AS is_measured_in_ga4,
    is_test,
    test_kind,
    COALESCE(test_kind, '') != 'ga4_only' AS in_oms,
    IF(is_test, 'cancelled', 'completed') AS order_status,
    hash_salt,
    oms_amount_mismatch_rate
  FROM flags
),
unmeasured AS (
  SELECT
    unmeasured_order_id AS order_id,
    CAST(NULL AS STRING) AS ga4_transaction_id,
    transaction_id AS template_transaction_id,
    user_pseudo_id AS ga_client_id,
    -- 基本は前にずらす。期間の頭からはみ出すときだけ後ろにずらす
    TIMESTAMP_ADD(purchased_at, INTERVAL IF(DATE_SUB(purchase_date, INTERVAL shift_days DAY) < DATE '2020-11-01', shift_days, -shift_days) DAY) AS ordered_at,
    DATE_ADD(purchase_date, INTERVAL IF(DATE_SUB(purchase_date, INTERVAL shift_days DAY) < DATE '2020-11-01', shift_days, -shift_days) DAY) AS order_date,
    FALSE AS is_measured_in_ga4,
    FALSE AS is_test,
    CAST(NULL AS STRING) AS test_kind,
    TRUE AS in_oms,
    'completed' AS order_status,
    hash_salt,
    oms_amount_mismatch_rate
  FROM flags
  WHERE spawns_unmeasured
),
all_orders AS (
  SELECT * FROM measured
  UNION ALL
  SELECT * FROM unmeasured
)
SELECT
  * EXCEPT (hash_salt, oms_amount_mismatch_rate),
  in_oms AND ABS(MOD(FARM_FINGERPRINT(CONCAT(hash_salt, '|oms_amount_mismatch|', order_id)), 1000000)) / 1000000 < oms_amount_mismatch_rate AS has_amount_mismatch
FROM all_orders;

-- 正解の明細（GA4 にだけあるテスト注文の明細も in_oms = FALSE で含める）
-- 商品は GA4 の取引の items。有効な商品がない取引には、商品を決定的に1つ割り当てる（数量 1）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_oms_order_lines` AS
WITH params AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
orders AS (
  SELECT
    order_id,
    ordered_at,
    in_oms,
    COALESCE(ga4_transaction_id, template_transaction_id) AS source_transaction_id
  FROM `${PROJECT_ID}.truth.gen_oms_orders`
),
catalog AS (
  SELECT item_id, ROW_NUMBER() OVER (ORDER BY item_id) AS idx
  FROM `${PROJECT_ID}.truth.gen_ga4_items`
),
catalog_size AS (
  SELECT COUNT(*) AS n FROM catalog
),
ga4_items AS (
  SELECT o.order_id, ti.item_id, ti.quantity, FALSE AS is_fallback_item
  FROM orders AS o
  JOIN `${PROJECT_ID}.truth.gen_ga4_transaction_items` AS ti
    ON ti.transaction_id = o.source_transaction_id
),
fallback_pick AS (
  SELECT
    o.order_id,
    MOD(ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_fallback_item|', o.source_transaction_id)), 1000000)), cs.n) + 1 AS idx
  FROM orders AS o
  CROSS JOIN params AS p
  CROSS JOIN catalog_size AS cs
  WHERE o.order_id NOT IN (SELECT order_id FROM ga4_items)
),
fallback_items AS (
  SELECT fp.order_id, c.item_id, 1 AS quantity, TRUE AS is_fallback_item
  FROM fallback_pick AS fp
  JOIN catalog AS c USING (idx)
),
items_all AS (
  SELECT * FROM ga4_items
  UNION ALL
  SELECT * FROM fallback_items
)
SELECT
  o.order_id,
  ROW_NUMBER() OVER (PARTITION BY o.order_id ORDER BY ia.item_id) AS line_number,
  ia.item_id AS product_id,
  ia.quantity,
  h.list_price AS unit_price,
  ROUND(h.list_price * ia.quantity, 2) AS line_amount,
  h.category AS category_at_order,
  ia.is_fallback_item,
  o.in_oms
FROM items_all AS ia
JOIN orders AS o USING (order_id)
JOIN `${PROJECT_ID}.truth.gen_pim_history` AS h
  ON h.product_id = ia.item_id
  AND h.is_true_version
  AND h.valid_from <= o.ordered_at
  AND (h.valid_to IS NULL OR o.ordered_at < h.valid_to);

-- 正解の返品（有効な注文のうち oms_partial_return_rate。明細の1行から、数量の一部か全部を返す）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_oms_returns` AS
WITH params AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
order_draws AS (
  SELECT
    o.order_id,
    o.ordered_at,
    p.hash_salt,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_return|', o.order_id)), 1000000)) / 1000000 AS u_return,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_return_qty|', o.order_id)), 1000000)) / 1000000 AS u_qty,
    ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_return_delay|', o.order_id)), 1000000)) / 1000000 AS u_delay,
    p.oms_partial_return_rate
  FROM `${PROJECT_ID}.truth.gen_oms_orders` AS o
  CROSS JOIN params AS p
  WHERE o.in_oms AND o.order_status = 'completed'
),
picked AS (
  SELECT
    l.order_id,
    l.line_number,
    l.product_id,
    l.quantity,
    l.unit_price,
    d.ordered_at,
    d.hash_salt,
    d.u_qty,
    d.u_delay,
    COUNT(*) OVER (PARTITION BY l.order_id) AS n_lines
  FROM `${PROJECT_ID}.truth.gen_oms_order_lines` AS l
  JOIN order_draws AS d USING (order_id)
  WHERE d.u_return < d.oms_partial_return_rate
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY l.order_id
    ORDER BY FARM_FINGERPRINT(CONCAT(d.hash_salt, '|oms_return_line|', l.order_id, '|', CAST(l.line_number AS STRING))), l.line_number
  ) = 1
),
sized AS (
  SELECT *, GREATEST(1, LEAST(quantity, CAST(CEIL(u_qty * quantity) AS INT64))) AS return_quantity
  FROM picked
)
SELECT
  CONCAT('R', UPPER(SUBSTR(TO_HEX(SHA256(CONCAT(hash_salt, '|oms_return_id|', order_id))), 1, 10))) AS return_id,
  order_id,
  line_number,
  product_id,
  return_quantity,
  ROUND(unit_price * return_quantity, 2) AS refund_amount,
  TIMESTAMP_ADD(ordered_at, INTERVAL CAST(3 + FLOOR(u_delay * 18) AS INT64) DAY) AS returned_at,
  n_lines = 1 AND return_quantity = quantity AS is_whole_order_returned
FROM sized;

-- src: 注文ヘッダ（金額差のある注文だけ送料と税がのる）
CREATE OR REPLACE TABLE `${PROJECT_ID}.src.oms_orders` AS
WITH params AS (
  SELECT * FROM `${PROJECT_ID}.src.trap_params`
),
merch AS (
  SELECT order_id, SUM(line_amount) AS merchandise_amount
  FROM `${PROJECT_ID}.truth.gen_oms_order_lines`
  GROUP BY order_id
),
amounts AS (
  SELECT
    o.order_id,
    o.ga_client_id,
    o.ordered_at,
    o.order_date,
    o.order_status,
    m.merchandise_amount,
    IF(o.has_amount_mismatch,
      CASE MOD(ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|oms_shipping|', o.order_id)), 1000000)), 3)
        WHEN 0 THEN NUMERIC '4.99' WHEN 1 THEN NUMERIC '7.99' ELSE NUMERIC '9.99' END,
      NUMERIC '0') AS shipping_fee,
    IF(o.has_amount_mismatch, ROUND(m.merchandise_amount * NUMERIC '0.10', 2), NUMERIC '0') AS tax_amount
  FROM `${PROJECT_ID}.truth.gen_oms_orders` AS o
  JOIN merch AS m USING (order_id)
  CROSS JOIN params AS p
  WHERE o.in_oms
)
SELECT
  order_id,
  ga_client_id,
  ordered_at,
  order_date,
  order_status,
  'USD' AS currency,
  merchandise_amount,
  shipping_fee,
  tax_amount,
  merchandise_amount + shipping_fee + tax_amount AS total_amount
FROM amounts;

-- src: 注文明細
CREATE OR REPLACE TABLE `${PROJECT_ID}.src.oms_order_lines` AS
SELECT
  order_id,
  line_number,
  product_id,
  quantity,
  unit_price,
  line_amount
FROM `${PROJECT_ID}.truth.gen_oms_order_lines`
WHERE in_oms;

-- src: 返品
CREATE OR REPLACE TABLE `${PROJECT_ID}.src.oms_returns` AS
SELECT
  return_id,
  order_id,
  line_number,
  product_id,
  return_quantity,
  refund_amount,
  returned_at
FROM `${PROJECT_ID}.truth.gen_oms_returns`;
