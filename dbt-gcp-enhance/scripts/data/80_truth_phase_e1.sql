-- フェーズ E1（Measures: fan-out しやすい問い）の正解 truth_f1〜truth_f6
-- 公開層（c1_star）の Mart から、粒度ごとに集計してから結合して作る（素直に JOIN すると行が増えて値がずれる問い）
-- 業務の定義は問いの文（specs/prompts_ja.yaml の text_user）に書く。E1 は定義ではなく fan-out だけを見るため

-- F1: 会員ランク別に、注文数・売上（明細金額の合計）・返金額（その注文の返品の refund_amount の合計）。キャンセルを除く、会員の注文だけ
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_f1` AS
WITH o AS (
  SELECT order_id, person_key FROM `${PROJECT_ID}.c1_star.fct_orders` WHERE NOT is_cancelled AND person_key IS NOT NULL
),
l AS (SELECT order_id, SUM(line_amount) AS sales FROM `${PROJECT_ID}.c1_star.fct_order_lines` GROUP BY order_id),
r AS (SELECT order_id, SUM(refund_amount) AS refund FROM `${PROJECT_ID}.c1_star.fct_returns` GROUP BY order_id)
SELECT m.member_rank, COUNT(*) AS orders, SUM(COALESCE(l.sales, 0)) AS sales_amount, SUM(COALESCE(r.refund, 0)) AS refund_amount
FROM o JOIN `${PROJECT_ID}.c1_star.dim_member` AS m USING (person_key)
LEFT JOIN l USING (order_id) LEFT JOIN r USING (order_id)
GROUP BY m.member_rank;

-- F2: 商品の現在のカテゴリ別に、閲覧数（view_item の商品行の数）と販売数量（キャンセルを除く明細の数量の合計）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_f2` AS
WITH v AS (
  SELECT p.category, COUNT(*) AS item_views
  FROM `${PROJECT_ID}.c1_star.fct_item_views` JOIN `${PROJECT_ID}.c1_star.dim_product` AS p USING (product_id)
  GROUP BY p.category
),
s AS (
  SELECT p.category, SUM(l.quantity) AS sold_quantity
  FROM `${PROJECT_ID}.c1_star.fct_order_lines` AS l JOIN `${PROJECT_ID}.c1_star.dim_product` AS p USING (product_id)
  WHERE NOT l.is_cancelled
  GROUP BY p.category
)
SELECT category, COALESCE(v.item_views, 0) AS item_views, COALESCE(s.sold_quantity, 0) AS sold_quantity
FROM v FULL JOIN s USING (category);

-- F3: 注文日の月別に、注文数・注文の merchandise_amount の合計・明細の数。キャンセルを除く
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_f3` AS
WITH o AS (
  SELECT DATE_TRUNC(order_date, MONTH) AS order_month, order_id, merchandise_amount
  FROM `${PROJECT_ID}.c1_star.fct_orders` WHERE NOT is_cancelled
),
l AS (SELECT order_id, COUNT(*) AS n FROM `${PROJECT_ID}.c1_star.fct_order_lines` GROUP BY order_id)
SELECT order_month, COUNT(*) AS orders, SUM(merchandise_amount) AS merchandise_amount, SUM(COALESCE(l.n, 0)) AS order_lines
FROM o LEFT JOIN l USING (order_id)
GROUP BY order_month;

-- F4: セッションの device_category 別に、セッション数・購入のあったセッション数（has_purchase）・
--     そのセッションに紐づく注文（キャンセルを除く）の売上（明細金額の合計）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_f4` AS
WITH s AS (
  SELECT device_category, COUNT(*) AS sessions, COUNTIF(has_purchase) AS purchase_sessions
  FROM `${PROJECT_ID}.c1_star.fct_sessions` GROUP BY device_category
),
sales AS (
  SELECT ss.device_category, SUM(l.line_amount) AS sales_amount
  FROM `${PROJECT_ID}.c1_star.fct_orders` AS o
  JOIN `${PROJECT_ID}.c1_star.fct_sessions` AS ss USING (session_key)
  JOIN `${PROJECT_ID}.c1_star.fct_order_lines` AS l USING (order_id)
  WHERE NOT o.is_cancelled
  GROUP BY ss.device_category
)
SELECT s.device_category, s.sessions, s.purchase_sessions, COALESCE(sales.sales_amount, 0) AS sales_amount
FROM s LEFT JOIN sales USING (device_category);

-- F5: 会員ランク別に、注文数・1注文あたりの平均 total_amount（小数2桁）・1注文あたりの平均明細数（小数4桁）。キャンセルを除く、会員の注文だけ
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_f5` AS
WITH o AS (
  SELECT order_id, person_key, total_amount FROM `${PROJECT_ID}.c1_star.fct_orders` WHERE NOT is_cancelled AND person_key IS NOT NULL
),
l AS (SELECT order_id, COUNT(*) AS n FROM `${PROJECT_ID}.c1_star.fct_order_lines` GROUP BY order_id)
SELECT m.member_rank, COUNT(*) AS orders, ROUND(AVG(o.total_amount), 2) AS avg_total_amount, ROUND(AVG(COALESCE(l.n, 0)), 4) AS avg_order_lines
FROM o JOIN `${PROJECT_ID}.c1_star.dim_member` AS m USING (person_key) LEFT JOIN l USING (order_id)
GROUP BY m.member_rank;

-- F6: 商品の現在のカテゴリ別に、返品数量の合計・販売数量の合計（キャンセルを除く明細）・返品率（返品数量 ÷ 販売数量。小数4桁）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_f6` AS
WITH r AS (
  SELECT p.category, SUM(x.return_quantity) AS returned_quantity
  FROM `${PROJECT_ID}.c1_star.fct_returns` AS x JOIN `${PROJECT_ID}.c1_star.dim_product` AS p USING (product_id)
  GROUP BY p.category
),
s AS (
  SELECT p.category, SUM(l.quantity) AS sold_quantity
  FROM `${PROJECT_ID}.c1_star.fct_order_lines` AS l JOIN `${PROJECT_ID}.c1_star.dim_product` AS p USING (product_id)
  WHERE NOT l.is_cancelled
  GROUP BY p.category
)
SELECT category, COALESCE(r.returned_quantity, 0) AS returned_quantity, s.sold_quantity,
  ROUND(SAFE_DIVIDE(COALESCE(r.returned_quantity, 0), s.sold_quantity), 4) AS return_rate
FROM s LEFT JOIN r USING (category);
