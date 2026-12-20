-- フェーズ D（Mart にない指標・切り口のアドホック分析）の正解テーブル
-- どの問いも、どの構成の公開層（Mart・Graph）にもない列を使う
--   D1・D2: GA4 の生データにしかない（staging にも Vault にもない）
--   D3・D4: staging と Raw Vault にはあるが、Mart にはない
-- 期間は 2020-11-01〜2021-01-31 の全体

-- D1: 流入キャンペーン（GA4 の traffic_source.name。端末を獲得したキャンペーン）別の、端末数・購入した端末数・売上
--     端末のキャンペーン = その端末の期間中で最初のイベントの traffic_source.name
--     購入した端末 = 有効な注文（OMS の completed）がある端末。売上 = その明細金額の合計
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_d1` AS
WITH device_campaign AS (
  SELECT
    user_pseudo_id,
    ARRAY_AGG(traffic_source.name ORDER BY event_timestamp LIMIT 1)[OFFSET(0)] AS campaign
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND user_pseudo_id IS NOT NULL
    AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
  GROUP BY user_pseudo_id
),
device_sales AS (
  SELECT ga_client_id AS user_pseudo_id, SUM(line_amount) AS sales_amount
  FROM `${PROJECT_ID}.truth.gen_valid_lines`
  GROUP BY ga_client_id
)
SELECT
  c.campaign,
  COUNT(*) AS devices,
  COUNT(s.user_pseudo_id) AS buyer_devices,
  COALESCE(SUM(s.sales_amount), 0) AS sales_amount
FROM device_campaign AS c
LEFT JOIN device_sales AS s USING (user_pseudo_id)
GROUP BY c.campaign;

-- D2: 商品のバリエーション（GA4 の items.item_variant）別の、商品閲覧（view_item の商品行）の数と閲覧した端末数
--     item_variant が NULL・空文字・'(not set)' の行は除く
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_d2` AS
SELECT
  i.item_variant,
  COUNT(*) AS item_views,
  COUNT(DISTINCT user_pseudo_id) AS devices
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`, UNNEST(items) AS i
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
  AND event_name = 'view_item'
  AND user_pseudo_id IS NOT NULL
  AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
  AND i.item_variant IS NOT NULL
  AND i.item_variant NOT IN ('', '(not set)')
GROUP BY i.item_variant;

-- D3: ランディングページ（セッションで最初の page_view の page_location。? 以降は除く）別の、セッション数と1セッションあたりの page_view 数
--     セッション = user_pseudo_id × ga_session_id。page_view がないセッションは除く。セッション数の多い順にトップ10（同数なら page の順）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_d3` AS
WITH pv AS (
  SELECT
    user_pseudo_id,
    (SELECT ep.value.int_value FROM UNNEST(event_params) AS ep WHERE ep.key = 'ga_session_id') AS ga_session_id,
    event_timestamp,
    REGEXP_REPLACE((SELECT ep.value.string_value FROM UNNEST(event_params) AS ep WHERE ep.key = 'page_location'), r'\?.*$', '') AS page
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND event_name = 'page_view'
    AND user_pseudo_id IS NOT NULL
    AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
),
sessions AS (
  SELECT
    user_pseudo_id,
    ga_session_id,
    ARRAY_AGG(page ORDER BY event_timestamp, page LIMIT 1)[OFFSET(0)] AS landing_page,
    COUNT(*) AS page_views
  FROM pv
  WHERE ga_session_id IS NOT NULL
  GROUP BY user_pseudo_id, ga_session_id
),
agg AS (
  SELECT
    landing_page,
    COUNT(*) AS sessions,
    ROUND(AVG(page_views), 4) AS page_views_per_session
  FROM sessions
  WHERE landing_page IS NOT NULL
  GROUP BY landing_page
)
SELECT
  ROW_NUMBER() OVER (ORDER BY sessions DESC, landing_page) AS rank_no,
  *
FROM agg
QUALIFY rank_no <= 10;

-- D4: 会員ランク別の、注文数・税額の合計・送料の合計・1注文あたりの送料（小数2桁）
--     対象 = 有効な注文（OMS の completed）のうち、会員（人物）の端末の注文。ランクは人物のランク
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_d4` AS
WITH valid_orders AS (
  SELECT DISTINCT order_id, ga_client_id
  FROM `${PROJECT_ID}.truth.gen_valid_lines`
)
SELECT
  dp.person_rank AS member_rank,
  COUNT(*) AS orders,
  SUM(o.tax_amount) AS tax_amount,
  SUM(o.shipping_fee) AS shipping_fee,
  ROUND(SUM(o.shipping_fee) / COUNT(*), 2) AS shipping_fee_per_order
FROM valid_orders AS v
JOIN `${PROJECT_ID}.src.oms_orders` AS o USING (order_id)
JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp ON dp.user_pseudo_id = v.ga_client_id
GROUP BY member_rank;
