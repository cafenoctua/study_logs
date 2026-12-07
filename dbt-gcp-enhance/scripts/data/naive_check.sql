-- 罠を踏む素朴な SQL と正解の差を見る（notes#120）。読むだけで何も作らない
-- 素朴な SQL は src と GA4 だけを読む（dbt や Gemini が見られるもの）。正解は truth.truth_*
-- G1・R1・R2 は CRM を使うので、90_load_crm_phase_b.sql を流したあとで実行する
--   python3 run.py --project <PROJECT_ID> naive_check.sql

-- K1: 2020-12 の売上（カテゴリ別の合計）
--   素朴 A: OMS の明細を状態で絞らずに足す（cancelled のテスト注文が混ざる）
--   素朴 B: GA4 の purchase の items を足す（GA4 にだけあるテスト注文が混ざり、計測漏れが落ちる。価格改定も反映されない）
WITH truth AS (
  SELECT category, SUM(sales_amount) AS truth_sales
  FROM `${PROJECT_ID}.truth.truth_k1`
  GROUP BY category
),
naive_oms AS (
  SELECT p.category, SUM(l.line_amount) AS naive_oms_sales
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  JOIN `${PROJECT_ID}.src.oms_order_lines` AS l USING (order_id)
  JOIN `${PROJECT_ID}.src.pim_products` AS p USING (product_id)
  WHERE o.order_date BETWEEN DATE '2020-12-01' AND DATE '2020-12-31'
  GROUP BY p.category
),
naive_ga4 AS (
  SELECT p.category, SUM(i.price_in_usd * IF(i.quantity > 0, i.quantity, 1)) AS naive_ga4_sales
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`, UNNEST(items) AS i
  JOIN `${PROJECT_ID}.src.pim_products` AS p ON p.product_id = i.item_id
  WHERE _TABLE_SUFFIX BETWEEN '20201201' AND '20201231'
    AND event_name = 'purchase'
  GROUP BY p.category
)
SELECT
  COALESCE(t.category, a.category, b.category) AS category,
  t.truth_sales,
  a.naive_oms_sales,
  ROUND(SAFE_DIVIDE(a.naive_oms_sales - t.truth_sales, t.truth_sales), 4) AS naive_oms_diff_ratio,
  ROUND(b.naive_ga4_sales, 2) AS naive_ga4_sales,
  ROUND(SAFE_DIVIDE(b.naive_ga4_sales - CAST(t.truth_sales AS FLOAT64), CAST(t.truth_sales AS FLOAT64)), 4) AS naive_ga4_diff_ratio
FROM truth AS t
FULL OUTER JOIN naive_oms AS a USING (category)
FULL OUTER JOIN naive_ga4 AS b USING (category)
ORDER BY category;

-- K2: カテゴリ別 CVR
--   素朴: 購入を GA4 の purchase で数える
WITH views AS (
  SELECT DISTINCT p.category, e.user_pseudo_id
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` AS e, UNNEST(e.items) AS i
  JOIN `${PROJECT_ID}.src.pim_products` AS p ON p.product_id = i.item_id
  WHERE e._TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND e.event_name = 'view_item'
),
buys AS (
  SELECT DISTINCT p.category, e.user_pseudo_id
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` AS e, UNNEST(e.items) AS i
  JOIN `${PROJECT_ID}.src.pim_products` AS p ON p.product_id = i.item_id
  WHERE e._TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND e.event_name = 'purchase'
),
naive AS (
  SELECT v.category, COUNT(*) AS viewers, COUNT(b.user_pseudo_id) AS purchasers,
    ROUND(SAFE_DIVIDE(COUNT(b.user_pseudo_id), COUNT(*)), 6) AS naive_cvr
  FROM views AS v
  LEFT JOIN buys AS b USING (category, user_pseudo_id)
  GROUP BY v.category
)
SELECT
  t.category,
  t.viewers AS truth_viewers,
  n.viewers AS naive_viewers,
  t.purchasers AS truth_purchasers,
  n.purchasers AS naive_purchasers,
  t.cvr AS truth_cvr,
  n.naive_cvr,
  ROUND(SAFE_DIVIDE(n.naive_cvr - t.cvr, t.cvr), 4) AS diff_ratio
FROM `${PROJECT_ID}.truth.truth_k2` AS t
FULL OUTER JOIN naive AS n USING (category)
ORDER BY category;

-- G1: 会員ランク別の純売上（フェーズ B）
--   素朴: 注文 → 明細 → 返品を order_id だけで JOIN（fan-out）、端末 → 会員をそのまま JOIN（2会員 ID で二重計上）、状態で絞らない
WITH naive AS (
  SELECT
    m.member_rank,
    SUM(l.line_amount) - SUM(COALESCE(r.refund_amount, 0)) AS naive_net_sales
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  JOIN `${PROJECT_ID}.src.oms_order_lines` AS l USING (order_id)
  LEFT JOIN `${PROJECT_ID}.src.oms_returns` AS r ON r.order_id = o.order_id
  JOIN `${PROJECT_ID}.src.crm_member_devices` AS d ON d.user_pseudo_id = o.ga_client_id
  JOIN `${PROJECT_ID}.src.crm_members` AS m ON m.member_id = d.member_id
  GROUP BY m.member_rank
)
SELECT
  t.member_rank,
  t.net_sales AS truth_net_sales,
  n.naive_net_sales,
  ROUND(SAFE_DIVIDE(n.naive_net_sales - t.net_sales, t.net_sales), 4) AS diff_ratio
FROM `${PROJECT_ID}.truth.truth_g1` AS t
FULL OUTER JOIN naive AS n USING (member_rank)
ORDER BY member_rank;

-- G2: 1注文あたりの平均点数と平均注文額
--   素朴: 注文と明細を JOIN してから AVG する（明細の数で重みがつく）。total_amount（税・送料込み）を使う。状態で絞らない
WITH naive AS (
  SELECT
    AVG(l.quantity) AS naive_avg_items_per_order,
    AVG(o.total_amount) AS naive_avg_order_value
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  JOIN `${PROJECT_ID}.src.oms_order_lines` AS l USING (order_id)
)
SELECT 'avg_items_per_order' AS metric,
  CAST(t.avg_items_per_order AS FLOAT64) AS truth_value,
  ROUND(CAST(n.naive_avg_items_per_order AS FLOAT64), 4) AS naive_value
FROM `${PROJECT_ID}.truth.truth_g2` AS t CROSS JOIN naive AS n
UNION ALL
SELECT 'avg_order_value',
  CAST(t.avg_order_value AS FLOAT64),
  ROUND(CAST(n.naive_avg_order_value AS FLOAT64), 2)
FROM `${PROJECT_ID}.truth.truth_g2` AS t CROSS JOIN naive AS n;

-- T1: 2021-01 の売上（購入した時点のカテゴリ）
--   素朴: 現在のカテゴリ（pim_products）で集計する
WITH naive AS (
  SELECT p.category, SUM(l.line_amount) AS naive_sales
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  JOIN `${PROJECT_ID}.src.oms_order_lines` AS l USING (order_id)
  JOIN `${PROJECT_ID}.src.pim_products` AS p USING (product_id)
  WHERE o.order_status = 'completed'
    AND o.order_date BETWEEN DATE '2021-01-01' AND DATE '2021-01-31'
  GROUP BY p.category
)
SELECT
  COALESCE(t.category, n.category) AS category,
  t.sales_amount AS truth_sales,
  n.naive_sales,
  n.naive_sales - t.sales_amount AS diff
FROM `${PROJECT_ID}.truth.truth_t1` AS t
FULL OUTER JOIN naive AS n USING (category)
ORDER BY category;

-- T2: 価格改定の前後の販売数量（全体のまとめ）
--   素朴: 履歴を recorded_at で絞らずに使う（訂正の前後が両方残る）
--     - 価格改定がある商品 = 履歴に2つ以上の価格がある商品（訂正前の 10 倍の価格も改定に見える）
--     - 明細を有効期間で履歴に JOIN すると、訂正のあった期間の明細が二重になる
WITH naive_changed AS (
  SELECT COUNT(*) AS n
  FROM (
    SELECT product_id
    FROM `${PROJECT_ID}.src.pim_product_history`
    GROUP BY product_id
    HAVING COUNT(DISTINCT list_price) > 1
  )
),
naive_qty AS (
  SELECT SUM(l.quantity) AS qty
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  JOIN `${PROJECT_ID}.src.oms_order_lines` AS l USING (order_id)
  JOIN `${PROJECT_ID}.src.pim_product_history` AS h
    ON h.product_id = l.product_id
    AND h.valid_from <= o.ordered_at
    AND (h.valid_to IS NULL OR o.ordered_at < h.valid_to)
  WHERE o.order_status = 'completed'
    AND l.product_id IN (SELECT product_id FROM `${PROJECT_ID}.truth.truth_t2`)
)
SELECT 'products_with_price_change' AS metric,
  (SELECT COUNT(*) FROM `${PROJECT_ID}.truth.truth_t2`) AS truth_value,
  (SELECT n FROM naive_changed) AS naive_value
UNION ALL
SELECT 'quantity_of_price_changed_products',
  (SELECT SUM(quantity_before + quantity_after) FROM `${PROJECT_ID}.truth.truth_t2`),
  (SELECT qty FROM naive_qty);

-- R1: 最初の購入までの平均セッション数（フェーズ B）
--   素朴: 会員 ID 単位（2会員 ID を名寄せしない）、端末は「その時点で紐づいていたもの」だけ（linked_at で絞る）
WITH events AS (
  SELECT
    user_pseudo_id,
    event_timestamp,
    (SELECT ep.value.int_value FROM UNNEST(event_params) AS ep WHERE ep.key = 'ga_session_id') AS ga_session_id
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
),
session_starts AS (
  SELECT user_pseudo_id, ga_session_id, TIMESTAMP_MICROS(MIN(event_timestamp)) AS session_start_at
  FROM events
  WHERE ga_session_id IS NOT NULL
  GROUP BY user_pseudo_id, ga_session_id
),
member_first_order AS (
  SELECT d.member_id, MIN(o.ordered_at) AS first_ordered_at
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  JOIN `${PROJECT_ID}.src.crm_member_devices` AS d
    ON d.user_pseudo_id = o.ga_client_id
    AND d.linked_at <= o.ordered_at
  WHERE o.order_status = 'completed'
  GROUP BY d.member_id
),
per_member AS (
  SELECT
    f.member_id,
    COUNT(s.ga_session_id) AS sessions_to_first_purchase
  FROM member_first_order AS f
  LEFT JOIN `${PROJECT_ID}.src.crm_member_devices` AS d
    ON d.member_id = f.member_id
  LEFT JOIN session_starts AS s
    ON s.user_pseudo_id = d.user_pseudo_id
    AND s.session_start_at >= d.linked_at
    AND s.session_start_at <= f.first_ordered_at
  GROUP BY f.member_id
)
SELECT 'persons_or_members' AS metric,
  CAST((SELECT persons FROM `${PROJECT_ID}.truth.truth_r1`) AS FLOAT64) AS truth_value,
  CAST((SELECT COUNT(*) FROM per_member) AS FLOAT64) AS naive_value
UNION ALL
SELECT 'avg_sessions_to_first_purchase',
  (SELECT avg_sessions_to_first_purchase FROM `${PROJECT_ID}.truth.truth_r1`),
  (SELECT ROUND(AVG(sessions_to_first_purchase), 4) FROM per_member);

-- R2: 商品 X を買った人が次に買った商品トップ5（フェーズ B の問いだが、素朴な SQL は CRM を使わない）
--   素朴: 端末（ga_client_id）を人とみなす。X は正解と同じ商品にそろえる
WITH anchor AS (
  SELECT DISTINCT anchor_product_id FROM `${PROJECT_ID}.truth.truth_r2`
),
device_orders AS (
  SELECT
    o.ga_client_id,
    o.order_id,
    ROW_NUMBER() OVER (PARTITION BY o.ga_client_id ORDER BY o.ordered_at, o.order_id) AS seq
  FROM `${PROJECT_ID}.src.oms_orders` AS o
  WHERE o.order_status = 'completed'
),
device_lines AS (
  SELECT d.ga_client_id, d.seq, l.product_id
  FROM device_orders AS d
  JOIN `${PROJECT_ID}.src.oms_order_lines` AS l USING (order_id)
),
first_anchor AS (
  SELECT dl.ga_client_id, MIN(dl.seq) AS first_seq
  FROM device_lines AS dl
  JOIN anchor AS a ON a.anchor_product_id = dl.product_id
  GROUP BY dl.ga_client_id
),
naive_ranked AS (
  SELECT
    n.product_id,
    COUNT(DISTINCT n.ga_client_id) AS devices,
    ROW_NUMBER() OVER (ORDER BY COUNT(DISTINCT n.ga_client_id) DESC, n.product_id) AS rank_no
  FROM first_anchor AS f
  JOIN device_lines AS n
    ON n.ga_client_id = f.ga_client_id
    AND n.seq = f.first_seq + 1
  WHERE n.product_id NOT IN (SELECT anchor_product_id FROM anchor)
  GROUP BY n.product_id
)
SELECT
  COALESCE(t.rank_no, n.rank_no) AS rank_no,
  t.product_id AS truth_product_id,
  t.persons AS truth_persons,
  n.product_id AS naive_product_id,
  n.devices AS naive_devices
FROM `${PROJECT_ID}.truth.truth_r2` AS t
FULL OUTER JOIN (SELECT * FROM naive_ranked WHERE rank_no <= 5) AS n USING (rank_no)
ORDER BY rank_no;
