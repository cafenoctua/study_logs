-- フェーズ C（複雑な問い）の正解テーブル。関係を何段もたどる問い・複数の指標を同時に出す問い
-- 共通の定義は 50_truth.sql と同じ（有効な明細 = truth.gen_valid_lines、人物 = truth.gen_device_person）
-- 期間は 2020-11-01〜2021-01-31 の全体

-- X1: クロスデバイスの閲覧 → 購入（カテゴリ単位）。注文した端末とは別の、同じ人物の端末で
--     そのカテゴリの商品を閲覧していた明細を、現在のカテゴリ別に集計する（人物数・明細数・売上）
--     閲覧は期間中のどこかであればよい（時刻の前後は問わない）。商品単位では閲覧と購入の ID が重ならないので、カテゴリで見る
-- たどる関係: 明細 → 注文 → 端末 → 人物 → 別の端末 → 閲覧 → 商品 → カテゴリ
-- 罠: 端末単位で閲覧を見る、同じ人物の2会員 ID で人物を二重に数える
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_x1` AS
WITH current_category AS (
  SELECT product_id, category
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_true_version AND valid_to IS NULL
),
buyer_lines AS (
  SELECT dp.person_id, l.ga_client_id, l.order_id, l.line_number, l.line_amount, l.current_category AS category
  FROM `${PROJECT_ID}.truth.gen_valid_lines` AS l
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp ON dp.user_pseudo_id = l.ga_client_id
),
person_views AS (
  SELECT DISTINCT dp.person_id, v.user_pseudo_id, c.category
  FROM `${PROJECT_ID}.truth.gen_ga4_item_views` AS v
  JOIN current_category AS c ON c.product_id = v.item_id
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp USING (user_pseudo_id)
),
cross_lines AS (
  SELECT b.*
  FROM buyer_lines AS b
  WHERE EXISTS (
    SELECT 1 FROM person_views AS v
    WHERE v.person_id = b.person_id AND v.user_pseudo_id != b.ga_client_id AND v.category = b.category)
)
SELECT
  category,
  COUNT(DISTINCT person_id) AS persons,
  COUNT(*) AS lines,
  SUM(line_amount) AS sales_amount
FROM cross_lines
GROUP BY category;

-- X2: 会員ランク別に、人物数・注文数・売上・返金額・返金率・セッション数・1人あたりセッション数を同時に出す
--     対象 = 有効な注文がある人物。セッション = その人物のすべての端末の、期間中のセッション
-- たどる関係: ランク ← 人物 → 端末 → 注文 → 明細 → 返品、人物 → 端末 → セッション
-- 罠: 注文・返品・セッションを1回の JOIN で数える fan-out、同じ人物の2会員 ID
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_x2` AS
WITH person_lines AS (
  SELECT dp.person_id, dp.person_rank, l.order_id, l.line_amount, l.refund_amount
  FROM `${PROJECT_ID}.truth.gen_valid_lines` AS l
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp ON dp.user_pseudo_id = l.ga_client_id
),
per_rank AS (
  SELECT
    person_rank AS member_rank,
    COUNT(DISTINCT person_id) AS persons,
    COUNT(DISTINCT order_id) AS orders,
    SUM(line_amount) AS gross_sales,
    SUM(refund_amount) AS refund_amount
  FROM person_lines
  GROUP BY member_rank
),
buyers AS (
  SELECT DISTINCT person_id, person_rank FROM person_lines
),
sessions AS (
  SELECT b.person_rank AS member_rank, COUNT(*) AS sessions
  FROM buyers AS b
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp USING (person_id)
  JOIN `${PROJECT_ID}.truth.gen_ga4_sessions` AS s ON s.user_pseudo_id = dp.user_pseudo_id
  GROUP BY member_rank
)
SELECT
  r.member_rank,
  r.persons,
  r.orders,
  r.gross_sales,
  r.refund_amount,
  ROUND(SAFE_DIVIDE(r.refund_amount, r.gross_sales), 4) AS refund_rate,
  COALESCE(s.sessions, 0) AS sessions,
  ROUND(COALESCE(s.sessions, 0) / r.persons, 4) AS sessions_per_person
FROM per_rank AS r
LEFT JOIN sessions AS s USING (member_rank);

-- X3: 同じ注文で一緒に買われた商品のペアのトップ5（注文数の多い順、同数なら product_a, product_b の順）と、
--     そのペアを含む注文のうち、どちらかの商品に返品がある注文の割合
-- たどる関係: 商品 ← 明細 → 注文 ← 明細 → 商品（自己参照）、明細 ← 返品
-- 罠: 同じ注文に同じ商品の明細が2行ある、ペアの向き（A-B と B-A）を二重に数える
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_x3` AS
WITH order_products AS (
  SELECT order_id, product_id, MAX(return_quantity > 0) AS returned
  FROM `${PROJECT_ID}.truth.gen_valid_lines`
  GROUP BY order_id, product_id
),
pairs AS (
  SELECT
    a.product_id AS product_a,
    b.product_id AS product_b,
    a.order_id,
    a.returned OR b.returned AS returned
  FROM order_products AS a
  JOIN order_products AS b ON a.order_id = b.order_id AND a.product_id < b.product_id
),
ranked AS (
  SELECT
    product_a,
    product_b,
    COUNT(*) AS orders,
    ROUND(COUNTIF(returned) / COUNT(*), 4) AS return_order_rate
  FROM pairs
  GROUP BY product_a, product_b
)
SELECT
  ROW_NUMBER() OVER (ORDER BY orders DESC, product_a, product_b) AS rank_no,
  *
FROM ranked
QUALIFY rank_no <= 5;

-- X4: 共購買の到達範囲（段数が可変）。起点 = 売上が最も大きい商品（同額なら product_id の小さい順）
--     1段 = 起点と同じ注文に入っている商品（起点を除く）
--     2段 = 1段の商品と同じ注文に入っている商品のうち、起点と1段の商品を除いたもの
--     段ごとに、商品数と、その商品の売上の合計（期間全体の有効な明細）
-- たどる関係: 商品 ← 明細 → 注文 ← 明細 → 商品 ← 明細 → 注文 ← 明細 → 商品
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_x4` AS
WITH op AS (
  SELECT DISTINCT order_id, product_id FROM `${PROJECT_ID}.truth.gen_valid_lines`
),
sales AS (
  SELECT product_id, SUM(line_amount) AS sales_amount
  FROM `${PROJECT_ID}.truth.gen_valid_lines`
  GROUP BY product_id
),
seed AS (
  SELECT product_id FROM sales ORDER BY sales_amount DESC, product_id LIMIT 1
),
hop1 AS (
  SELECT DISTINCT b.product_id
  FROM seed AS s
  JOIN op AS a ON a.product_id = s.product_id
  JOIN op AS b ON b.order_id = a.order_id
  WHERE b.product_id != s.product_id
),
hop2 AS (
  SELECT DISTINCT b.product_id
  FROM hop1 AS h
  JOIN op AS a ON a.product_id = h.product_id
  JOIN op AS b ON b.order_id = a.order_id
  WHERE b.product_id NOT IN (SELECT product_id FROM seed)
    AND b.product_id NOT IN (SELECT product_id FROM hop1)
),
hops AS (
  SELECT 1 AS hop, product_id FROM hop1
  UNION ALL
  SELECT 2 AS hop, product_id FROM hop2
)
SELECT
  (SELECT product_id FROM seed) AS seed_product_id,
  h.hop,
  COUNT(*) AS products,
  SUM(s.sales_amount) AS sales_amount
FROM hops AS h
JOIN sales AS s USING (product_id)
GROUP BY h.hop;

-- X5: 2回目の購入までのセッション。有効な注文が2つ以上ある人物について、
--     1回目の注文の時刻より後に始まり、2回目の注文の時刻以前に始まったセッションの数（人物のすべての端末）
--     会員ランク別に、人物数と1人あたりの平均セッション数
-- たどる関係: ランク ← 人物 → 端末 → 注文（順番）、人物 → 端末 → セッション（時刻の範囲）
-- 罠: 端末単位で注文の順番を付ける、同じ人物の2会員 ID
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_x5` AS
WITH person_orders AS (
  SELECT DISTINCT dp.person_id, dp.person_rank, l.order_id, l.ordered_at
  FROM `${PROJECT_ID}.truth.gen_valid_lines` AS l
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp ON dp.user_pseudo_id = l.ga_client_id
),
numbered AS (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY person_id ORDER BY ordered_at, order_id) AS seq
  FROM person_orders
),
windows AS (
  SELECT
    person_id,
    ANY_VALUE(person_rank) AS member_rank,
    MAX(IF(seq = 1, ordered_at, NULL)) AS first_at,
    MAX(IF(seq = 2, ordered_at, NULL)) AS second_at
  FROM numbered
  GROUP BY person_id
  HAVING second_at IS NOT NULL
),
per_person AS (
  SELECT
    w.person_id,
    w.member_rank,
    COUNT(s.ga_session_id) AS sessions_between
  FROM windows AS w
  LEFT JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp ON dp.person_id = w.person_id
  LEFT JOIN `${PROJECT_ID}.truth.gen_ga4_sessions` AS s
    ON s.user_pseudo_id = dp.user_pseudo_id
    AND s.session_start_at > w.first_at
    AND s.session_start_at <= w.second_at
  GROUP BY w.person_id, w.member_rank
)
SELECT
  member_rank,
  COUNT(*) AS persons,
  SUM(sessions_between) AS sessions,
  ROUND(AVG(sessions_between), 4) AS avg_sessions_between
FROM per_person
GROUP BY member_rank;
