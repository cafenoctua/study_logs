-- GA4 の実キーを整えた中間テーブル（truth データセットに置く。dbt からは読まない）
-- ダミーソース（OMS / PIM / CRM）はすべてここから派生させる
-- キーの除外条件はこのファイルにだけ書く。D1 の結果を見て直すときはここを直す
--   無効値 = NULL・空文字・'<Other>'・'(not set)'

-- 端末（user_pseudo_id）。CRM の元にする
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_ga4_users` AS
SELECT
  user_pseudo_id,
  TIMESTAMP_MICROS(MIN(event_timestamp)) AS first_seen_at,
  TIMESTAMP_MICROS(MAX(event_timestamp)) AS last_seen_at
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
  AND user_pseudo_id IS NOT NULL
  AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
GROUP BY user_pseudo_id;

-- 商品（item_id）。PIM の元にする。名前・カテゴリ・価格は最頻値（同数なら値の順）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_ga4_items` AS
WITH item_rows AS (
  SELECT i.item_id, i.item_name, i.item_category, i.price_in_usd
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`, UNNEST(items) AS i
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND i.item_id IS NOT NULL
    AND i.item_id NOT IN ('', '<Other>', '(not set)')
),
name_mode AS (
  SELECT item_id, ARRAY_AGG(item_name ORDER BY n DESC, item_name LIMIT 1)[OFFSET(0)] AS item_name
  FROM (
    SELECT item_id, item_name, COUNT(*) AS n
    FROM item_rows
    WHERE item_name IS NOT NULL AND item_name NOT IN ('', '<Other>', '(not set)')
    GROUP BY item_id, item_name
  )
  GROUP BY item_id
),
category_mode AS (
  SELECT item_id, ARRAY_AGG(item_category ORDER BY n DESC, item_category LIMIT 1)[OFFSET(0)] AS item_category
  FROM (
    SELECT item_id, item_category, COUNT(*) AS n
    FROM item_rows
    WHERE item_category IS NOT NULL AND item_category NOT IN ('', '<Other>', '(not set)')
    GROUP BY item_id, item_category
  )
  GROUP BY item_id
),
price_mode AS (
  SELECT item_id, ARRAY_AGG(price_in_usd ORDER BY n DESC, price_in_usd DESC LIMIT 1)[OFFSET(0)] AS price_in_usd
  FROM (
    SELECT item_id, price_in_usd, COUNT(*) AS n
    FROM item_rows
    WHERE price_in_usd > 0
    GROUP BY item_id, price_in_usd
  )
  GROUP BY item_id
)
SELECT
  ids.item_id,
  COALESCE(nm.item_name, CONCAT('Item ', ids.item_id)) AS item_name,
  COALESCE(cm.item_category, 'Uncategorized') AS item_category,
  -- 価格が1度も取れない商品は、5.00〜99.99 の仮の価格を決定的に割り当てる
  ROUND(COALESCE(
    pm.price_in_usd,
    5 + ABS(MOD(FARM_FINGERPRINT(CONCAT(p.hash_salt, '|fallback_price|', ids.item_id)), 9500)) / 100
  ), 2) AS base_price,
  pm.price_in_usd IS NULL AS is_fallback_price,
  cm.item_category IS NULL AS is_fallback_category
FROM (SELECT DISTINCT item_id FROM item_rows) AS ids
LEFT JOIN name_mode AS nm USING (item_id)
LEFT JOIN category_mode AS cm USING (item_id)
LEFT JOIN price_mode AS pm USING (item_id)
CROSS JOIN `${PROJECT_ID}.src.trap_params` AS p;

-- 取引（transaction_id）。OMS の注文の元にする
-- 同じ transaction_id が複数の purchase イベントにあれば、最初のイベント（時刻 → user_pseudo_id 順）を正とする
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_ga4_transactions` AS
WITH purchases AS (
  SELECT
    ecommerce.transaction_id AS transaction_id,
    user_pseudo_id,
    event_timestamp,
    event_date,
    ecommerce.purchase_revenue_in_usd AS ga4_revenue_usd
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND event_name = 'purchase'
    AND ecommerce.transaction_id IS NOT NULL
    AND ecommerce.transaction_id NOT IN ('', '<Other>', '(not set)')
    AND user_pseudo_id IS NOT NULL
    AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
),
per_tid AS (
  SELECT
    transaction_id,
    ARRAY_AGG(
      STRUCT(user_pseudo_id, event_timestamp, event_date, ga4_revenue_usd)
      ORDER BY event_timestamp, user_pseudo_id LIMIT 1
    )[OFFSET(0)] AS first_event,
    COUNT(*) AS n_purchase_events,
    COUNT(DISTINCT user_pseudo_id) AS n_users
  FROM purchases
  GROUP BY transaction_id
)
SELECT
  transaction_id,
  first_event.user_pseudo_id AS user_pseudo_id,
  TIMESTAMP_MICROS(first_event.event_timestamp) AS purchased_at,
  PARSE_DATE('%Y%m%d', first_event.event_date) AS purchase_date,
  first_event.ga4_revenue_usd AS ga4_revenue_usd,
  n_purchase_events,
  n_users
FROM per_tid;

-- 取引の商品（最初の purchase イベントの items）。同じ item_id は数量を足して1行にする
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_ga4_transaction_items` AS
WITH first_event AS (
  SELECT ecommerce.transaction_id AS transaction_id, items
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND event_name = 'purchase'
    AND ecommerce.transaction_id IS NOT NULL
    AND ecommerce.transaction_id NOT IN ('', '<Other>', '(not set)')
    AND user_pseudo_id IS NOT NULL
    AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY ecommerce.transaction_id
    ORDER BY event_timestamp, user_pseudo_id, TO_JSON_STRING(items)
  ) = 1
)
SELECT
  transaction_id,
  i.item_id,
  SUM(IF(i.quantity > 0, i.quantity, 1)) AS quantity
FROM first_event, UNNEST(items) AS i
WHERE i.item_id IS NOT NULL
  AND i.item_id NOT IN ('', '<Other>', '(not set)')
GROUP BY transaction_id, i.item_id;
