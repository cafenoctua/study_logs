-- D1: GA4 サンプルのキーの品質を調べる（notes#116）
-- 読むだけで何も作らない。1文 = 1つの結果表。スキャンは8文の合計で約 3.2 GB（dry run の値）
-- 「無効値」= NULL・空文字・'<Other>'・'(not set)'

-- 1. イベント別の件数（期間全体）
SELECT
  event_name,
  COUNT(*) AS events,
  COUNT(DISTINCT user_pseudo_id) AS users,
  MIN(event_date) AS first_date,
  MAX(event_date) AS last_date
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
GROUP BY event_name
ORDER BY events DESC;

-- 2. 日別の件数（イベント全体と、購入まわり）
SELECT
  event_date,
  COUNT(*) AS events,
  COUNT(DISTINCT user_pseudo_id) AS users,
  COUNTIF(event_name = 'view_item') AS view_item_events,
  COUNTIF(event_name = 'purchase') AS purchase_events,
  COUNT(DISTINCT IF(event_name = 'purchase', ecommerce.transaction_id, NULL)) AS distinct_transaction_ids
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
GROUP BY event_date
ORDER BY event_date;

-- 3. 日別 × イベント別の件数（縦持ち）
SELECT
  event_date,
  event_name,
  COUNT(*) AS events
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
GROUP BY event_date, event_name
ORDER BY event_date, event_name;

-- 4. キーごとの品質（NULL・空文字・<Other>・(not set) の割合）
WITH ev AS (
  SELECT *
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
),
key_values AS (
  SELECT 'user_pseudo_id' AS key_name, 'all events' AS scope, user_pseudo_id AS v FROM ev
  UNION ALL
  SELECT 'user_id', 'all events', user_id FROM ev
  UNION ALL
  SELECT 'ecommerce.transaction_id', 'all events', ecommerce.transaction_id FROM ev
  UNION ALL
  SELECT 'ecommerce.transaction_id', 'purchase', ecommerce.transaction_id FROM ev WHERE event_name = 'purchase'
  UNION ALL
  SELECT 'items.item_id', 'all events', i.item_id FROM ev, UNNEST(items) AS i
  UNION ALL
  SELECT 'items.item_id', 'purchase', i.item_id FROM ev, UNNEST(items) AS i WHERE event_name = 'purchase'
  UNION ALL
  SELECT 'items.item_id', 'view_item', i.item_id FROM ev, UNNEST(items) AS i WHERE event_name = 'view_item'
  UNION ALL
  SELECT 'items.item_category', 'all events', i.item_category FROM ev, UNNEST(items) AS i
  UNION ALL
  SELECT 'items.item_name', 'all events', i.item_name FROM ev, UNNEST(items) AS i
  UNION ALL
  SELECT
    'event_params.ga_session_id',
    'all events',
    CAST((SELECT ep.value.int_value FROM UNNEST(event_params) AS ep WHERE ep.key = 'ga_session_id') AS STRING)
  FROM ev
)
SELECT
  key_name,
  scope,
  COUNT(*) AS n,
  COUNTIF(v IS NULL) AS null_cnt,
  COUNTIF(v = '') AS empty_cnt,
  COUNTIF(v = '<Other>') AS other_cnt,
  COUNTIF(v = '(not set)') AS not_set_cnt,
  ROUND(SAFE_DIVIDE(COUNTIF(v IS NULL), COUNT(*)), 4) AS null_ratio,
  ROUND(SAFE_DIVIDE(COUNTIF(v = ''), COUNT(*)), 4) AS empty_ratio,
  ROUND(SAFE_DIVIDE(COUNTIF(v = '<Other>'), COUNT(*)), 4) AS other_ratio,
  ROUND(SAFE_DIVIDE(COUNTIF(v = '(not set)'), COUNT(*)), 4) AS not_set_ratio,
  COUNT(DISTINCT v) AS distinct_values,
  COUNT(DISTINCT IF(v IN ('', '<Other>', '(not set)'), NULL, v)) AS distinct_valid_values
FROM key_values
GROUP BY key_name, scope
ORDER BY key_name, scope;

-- 5. 購入イベントと transaction_id の対応
WITH purchases AS (
  SELECT
    user_pseudo_id,
    event_timestamp,
    ecommerce.transaction_id AS tid,
    ecommerce.purchase_revenue_in_usd AS revenue,
    ARRAY_LENGTH(items) AS n_items,
    (SELECT COUNTIF(i.item_id IS NOT NULL AND i.item_id NOT IN ('', '<Other>', '(not set)')) FROM UNNEST(items) AS i) AS n_valid_items
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND event_name = 'purchase'
),
valid AS (
  SELECT * FROM purchases
  WHERE tid IS NOT NULL AND tid NOT IN ('', '<Other>', '(not set)')
),
per_tid AS (
  SELECT tid, COUNT(*) AS n_events, COUNT(DISTINCT user_pseudo_id) AS n_users
  FROM valid
  GROUP BY tid
)
SELECT 'purchase events' AS metric, COUNT(*) AS value FROM purchases
UNION ALL SELECT 'purchase events with valid transaction_id', COUNT(*) FROM valid
UNION ALL SELECT 'distinct valid transaction_id', COUNT(*) FROM per_tid
UNION ALL SELECT 'transaction_id seen in 2+ purchase events', COUNTIF(n_events > 1) FROM per_tid
UNION ALL SELECT 'transaction_id seen with 2+ user_pseudo_id', COUNTIF(n_users > 1) FROM per_tid
UNION ALL SELECT 'purchase events without items', COUNTIF(COALESCE(n_items, 0) = 0) FROM purchases
UNION ALL SELECT 'purchase events (valid tid) without valid item_id', COUNTIF(n_valid_items = 0) FROM valid
UNION ALL SELECT 'purchase events with NULL revenue', COUNTIF(revenue IS NULL) FROM purchases
UNION ALL SELECT 'purchase events with revenue <= 0', COUNTIF(revenue <= 0) FROM purchases;

-- 6. transaction_id の形（長さ・数字だけか）。ダミーの注文 ID が実 ID とぶつからない形を決めるため
SELECT
  LENGTH(ecommerce.transaction_id) AS tid_length,
  REGEXP_CONTAINS(ecommerce.transaction_id, r'^[0-9]+$') AS is_numeric,
  COUNT(DISTINCT ecommerce.transaction_id) AS distinct_tids,
  MIN(ecommerce.transaction_id) AS min_tid,
  MAX(ecommerce.transaction_id) AS max_tid
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
  AND event_name = 'purchase'
  AND ecommerce.transaction_id IS NOT NULL
  AND ecommerce.transaction_id NOT IN ('', '<Other>', '(not set)')
GROUP BY tid_length, is_numeric
ORDER BY tid_length, is_numeric;

-- 7. 購入した商品の数量・価格の品質（PIM の基準価格と OMS の明細の元にする）
SELECT
  COUNT(*) AS purchase_item_rows,
  COUNTIF(i.quantity IS NULL) AS quantity_null,
  COUNTIF(i.quantity <= 0) AS quantity_le_0,
  COUNTIF(i.price_in_usd IS NULL) AS price_null,
  COUNTIF(i.price_in_usd <= 0) AS price_le_0,
  COUNT(DISTINCT i.item_id) AS distinct_item_ids,
  APPROX_QUANTILES(i.quantity, 4) AS quantity_quartiles,
  APPROX_QUANTILES(i.price_in_usd, 4) AS price_quartiles
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`, UNNEST(items) AS i
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
  AND event_name = 'purchase';

-- 8. 同じ item_id で価格・カテゴリが何通りあるか（PIM の初期値をどう決めるか）
WITH item_rows AS (
  SELECT i.item_id, i.price_in_usd, i.item_category
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`, UNNEST(items) AS i
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND i.item_id IS NOT NULL
    AND i.item_id NOT IN ('', '<Other>', '(not set)')
),
per_item AS (
  SELECT
    item_id,
    COUNT(DISTINCT price_in_usd) AS n_prices,
    COUNT(DISTINCT IF(item_category IN ('', '<Other>', '(not set)'), NULL, item_category)) AS n_valid_categories
  FROM item_rows
  GROUP BY item_id
)
SELECT
  COUNT(*) AS items,
  COUNTIF(n_prices = 0) AS items_without_price,
  COUNTIF(n_prices = 1) AS items_with_1_price,
  COUNTIF(n_prices > 1) AS items_with_2plus_prices,
  COUNTIF(n_valid_categories = 0) AS items_without_valid_category,
  COUNTIF(n_valid_categories = 1) AS items_with_1_category,
  COUNTIF(n_valid_categories > 1) AS items_with_2plus_categories
FROM per_item;
