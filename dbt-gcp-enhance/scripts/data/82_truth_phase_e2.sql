-- フェーズ E2（Graph: 3〜5段のたどり。notes#158）の正解 truth_h1〜truth_h6
-- 公開層（c1_star）の Mart から作る。業務の定義は問いの文に書き、たどり方（どこからどこへ結ぶか）だけを見る
-- キャンセルされた注文は、すべての問いで除く

-- H1: 返品 → 注文 → セッション（3段）。セッションの traffic_source 別に、返品の refund_amount の合計と返品の件数
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_h1` AS
SELECT s.traffic_source, SUM(r.refund_amount) AS refund_amount, COUNT(*) AS returns
FROM `${PROJECT_ID}.c1_star.fct_returns` AS r
JOIN `${PROJECT_ID}.c1_star.fct_orders` AS o USING (order_id)
JOIN `${PROJECT_ID}.c1_star.fct_sessions` AS s ON s.session_key = o.session_key
WHERE NOT o.is_cancelled
GROUP BY s.traffic_source;

-- H2: 明細 → 注文 → 会員、明細 → 商品（4段）。会員ランク × 商品の現在のカテゴリ別に、販売数量
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_h2` AS
SELECT m.member_rank, p.category, SUM(l.quantity) AS sold_quantity
FROM `${PROJECT_ID}.c1_star.fct_order_lines` AS l
JOIN `${PROJECT_ID}.c1_star.fct_orders` AS o USING (order_id)
JOIN `${PROJECT_ID}.c1_star.dim_member` AS m ON m.person_key = o.person_key
JOIN `${PROJECT_ID}.c1_star.dim_product` AS p ON p.product_id = l.product_id
WHERE NOT o.is_cancelled
GROUP BY m.member_rank, p.category;

-- H3: 返品 → 注文 → セッション、返品 → 商品（4段）。セッションの device_category × 商品の現在のカテゴリ別に、返品数量
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_h3` AS
SELECT s.device_category, p.category, SUM(r.return_quantity) AS returned_quantity
FROM `${PROJECT_ID}.c1_star.fct_returns` AS r
JOIN `${PROJECT_ID}.c1_star.fct_orders` AS o USING (order_id)
JOIN `${PROJECT_ID}.c1_star.fct_sessions` AS s ON s.session_key = o.session_key
JOIN `${PROJECT_ID}.c1_star.dim_product` AS p ON p.product_id = r.product_id
WHERE NOT o.is_cancelled
GROUP BY s.device_category, p.category;

-- H4: 注文 → セッション、注文 → 会員（3段）。セッションの traffic_medium 別に、注文した会員の人数（person_key の数）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_h4` AS
SELECT s.traffic_medium, COUNT(DISTINCT o.person_key) AS members
FROM `${PROJECT_ID}.c1_star.fct_orders` AS o
JOIN `${PROJECT_ID}.c1_star.fct_sessions` AS s ON s.session_key = o.session_key
WHERE NOT o.is_cancelled AND o.person_key IS NOT NULL
GROUP BY s.traffic_medium;

-- H5: 明細 → 商品、明細 → 注文 → セッション（4段）。商品の現在のカテゴリ別に、そのカテゴリの商品を含む注文が
--     紐づくセッションの数と、それらのセッションの page_view_count の平均（セッションごとに1回だけ数える。小数2桁）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_h5` AS
WITH cs AS (
  SELECT DISTINCT p.category, s.session_key, s.page_view_count
  FROM `${PROJECT_ID}.c1_star.fct_order_lines` AS l
  JOIN `${PROJECT_ID}.c1_star.fct_orders` AS o USING (order_id)
  JOIN `${PROJECT_ID}.c1_star.fct_sessions` AS s ON s.session_key = o.session_key
  JOIN `${PROJECT_ID}.c1_star.dim_product` AS p ON p.product_id = l.product_id
  WHERE NOT o.is_cancelled
)
SELECT category, COUNT(*) AS sessions, ROUND(AVG(page_view_count), 2) AS avg_page_views
FROM cs GROUP BY category;

-- H6: 返品 → 明細 → 注文 → 会員、明細 → 商品の版（5段）。会員ランク別に、返品された明細の、注文時点の商品カテゴリ
--     （dim_product_version.category）ごとの返金額。返品の order_line_id で明細を引き、明細の product_version_key で版を引く
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_h6` AS
SELECT m.member_rank, v.category AS category_at_order, SUM(r.refund_amount) AS refund_amount
FROM `${PROJECT_ID}.c1_star.fct_returns` AS r
JOIN `${PROJECT_ID}.c1_star.fct_order_lines` AS l USING (order_line_id)
JOIN `${PROJECT_ID}.c1_star.fct_orders` AS o ON o.order_id = l.order_id
JOIN `${PROJECT_ID}.c1_star.dim_member` AS m ON m.person_key = o.person_key
JOIN `${PROJECT_ID}.c1_star.dim_product_version` AS v ON v.product_version_key = l.product_version_key
WHERE NOT o.is_cancelled
GROUP BY m.member_rank, v.category;
