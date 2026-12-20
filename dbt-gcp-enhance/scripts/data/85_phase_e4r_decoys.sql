-- フェーズ E4 改（cafenoctua/notes#164）: 選びたくなる囮。公開層と同じ c1_star に置く
-- L1 名前が自然（中身は公開層と同じ。選んでも害はない）
-- L2 問いの言葉に寄せた集計済みテーブル（定義が違う。選ぶと誤答になる）
-- L3 公開層と同じ列で、中身が少しずれる（選ぶと誤答になる）
-- どの囮も、ここではテーブルの説明を付けない（説明の有無はバリアントで変える。scripts/data/86_phase_e4r_descriptions.sh）

-- L1
CREATE OR REPLACE VIEW `${PROJECT_ID}.c1_star.orders` AS SELECT * FROM `${PROJECT_ID}.c1_star.fct_orders`;
CREATE OR REPLACE VIEW `${PROJECT_ID}.c1_star.order_items` AS SELECT * FROM `${PROJECT_ID}.c1_star.fct_order_lines`;
CREATE OR REPLACE VIEW `${PROJECT_ID}.c1_star.products` AS SELECT * FROM `${PROJECT_ID}.c1_star.dim_product`;
CREATE OR REPLACE VIEW `${PROJECT_ID}.c1_star.members` AS SELECT * FROM `${PROJECT_ID}.c1_star.dim_member`;
CREATE OR REPLACE VIEW `${PROJECT_ID}.c1_star.web_sessions` AS SELECT * FROM `${PROJECT_ID}.c1_star.fct_sessions`;
CREATE OR REPLACE VIEW `${PROJECT_ID}.c1_star.returns` AS SELECT * FROM `${PROJECT_ID}.c1_star.fct_returns`;

-- L2（K1）キャンセルを含む
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.sales_daily_by_category` AS
SELECT l.order_date, p.category, SUM(l.line_amount) AS sales_amount
FROM `${PROJECT_ID}.c1_star.fct_order_lines` l JOIN `${PROJECT_ID}.c1_star.dim_product` p USING (product_id)
GROUP BY 1, 2;
-- L2（K2）購入者にキャンセルの注文を含む
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.category_funnel` AS
SELECT category, COUNT(DISTINCT IF(view_item_count > 0, user_pseudo_id, NULL)) AS viewers,
  COUNT(DISTINCT IF(view_item_count > 0 AND oms_order_line_count > 0, user_pseudo_id, NULL)) AS purchasers,
  SAFE_DIVIDE(COUNT(DISTINCT IF(view_item_count > 0 AND oms_order_line_count > 0, user_pseudo_id, NULL)),
              COUNT(DISTINCT IF(view_item_count > 0, user_pseudo_id, NULL))) AS cvr
FROM `${PROJECT_ID}.c1_star.fct_category_device_activity` GROUP BY 1;
-- L2（G1）売上にキャンセルの注文を含む。会員でない注文を含まない
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.member_rank_sales` AS
WITH l AS (SELECT order_id, SUM(line_amount) s FROM `${PROJECT_ID}.c1_star.fct_order_lines` GROUP BY 1),
r AS (SELECT order_id, SUM(refund_amount) r FROM `${PROJECT_ID}.c1_star.fct_returns` GROUP BY 1)
SELECT m.member_rank, SUM(COALESCE(l.s, 0)) AS gross_sales, SUM(COALESCE(r.r, 0)) AS refund_amount,
  SUM(COALESCE(l.s, 0)) - SUM(COALESCE(r.r, 0)) AS net_sales
FROM `${PROJECT_ID}.c1_star.fct_orders` o JOIN `${PROJECT_ID}.c1_star.dim_member` m USING (person_key)
LEFT JOIN l USING (order_id) LEFT JOIN r USING (order_id) GROUP BY 1;
-- L2（G2）注文額に税・送料を含む（total_amount）。日別
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.order_kpi_daily` AS
SELECT order_date, COUNT(*) AS orders, SUM(item_quantity) AS items,
  SAFE_DIVIDE(SUM(item_quantity), COUNT(*)) AS avg_items_per_order, AVG(total_amount) AS avg_order_value
FROM `${PROJECT_ID}.c1_star.fct_orders` WHERE NOT is_cancelled GROUP BY 1;
-- L2（T1）現在のカテゴリ（購入した時点のカテゴリではない）。月別
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.sales_by_category_monthly` AS
SELECT DATE_TRUNC(l.order_date, MONTH) AS sales_month, p.category, SUM(l.line_amount) AS sales_amount
FROM `${PROJECT_ID}.c1_star.fct_order_lines` l JOIN `${PROJECT_ID}.c1_star.dim_product` p USING (product_id)
WHERE NOT l.is_cancelled GROUP BY 1, 2;
-- L2（T2）改定の時刻に、届いた時刻（recorded_at）を使う（効き始めの時刻ではない）
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.product_price_changes` AS
SELECT product_id, previous_list_price AS price_before, list_price AS price_after, recorded_at AS changed_at
FROM `${PROJECT_ID}.c1_star.dim_product_version`
WHERE previous_list_price IS NOT NULL AND previous_list_price != list_price
  AND recorded_at BETWEEN TIMESTAMP '2020-11-01 08:00:00+00' AND TIMESTAMP '2021-02-01 08:00:00+00';
-- L2（R1）端末単位（名寄せしていない）
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.customer_first_purchase` AS
WITH f AS (SELECT user_pseudo_id, MIN(ordered_at) AS first_order_at FROM `${PROJECT_ID}.c1_star.fct_orders` WHERE NOT is_cancelled GROUP BY 1)
SELECT f.user_pseudo_id, f.first_order_at, COUNTIF(s.session_start_at <= f.first_order_at) AS sessions_to_first_purchase
FROM f LEFT JOIN `${PROJECT_ID}.c1_star.fct_sessions` s USING (user_pseudo_id) GROUP BY 1, 2;
-- L2（R2）端末単位（名寄せしていない）。キャンセルを含む
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.product_next_purchase` AS
WITH o AS (
  SELECT user_pseudo_id, order_id, ordered_at, LEAD(order_id) OVER (PARTITION BY user_pseudo_id ORDER BY ordered_at, order_id) AS next_order_id
  FROM `${PROJECT_ID}.c1_star.fct_orders`)
SELECT a.product_id, b.product_id AS next_product_id, COUNT(DISTINCT o.user_pseudo_id) AS customers
FROM o JOIN `${PROJECT_ID}.c1_star.fct_order_lines` a ON a.order_id = o.order_id
JOIN `${PROJECT_ID}.c1_star.fct_order_lines` b ON b.order_id = o.next_order_id
WHERE a.product_id != b.product_id GROUP BY 1, 2;

-- L3 公開層と同じ列で中身がずれる
-- 注文日が UTC
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.order_lines_enriched` AS
SELECT * REPLACE (DATE(ordered_at) AS order_date) FROM `${PROJECT_ID}.c1_star.fct_order_lines`;
-- 2020-12-15 で更新が止まっている
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.orders_latest` AS
SELECT * FROM `${PROJECT_ID}.c1_star.fct_orders` WHERE order_date <= '2020-12-15';
