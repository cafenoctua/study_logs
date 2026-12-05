-- 8問の正解テーブル（notes#120）。生成時の真の値（truth.gen_*）から作る
-- 共通の定義
--   売上     = OMS の明細金額（line_amount）の合計。税・送料は含まない。cancelled（テスト注文）は除く。返品は差し引かない
--   純売上   = 売上 - 返金額（refund_amount）。返品は返品日ではなく、元の注文に付ける
--   日付     = OMS の order_date（America/Los_Angeles）
--   人物     = CRM の名寄せの結果（同じ人物の2会員 ID は1人。紐づけは linked_at によらず、過去にさかのぼって効かせる）
--   現在のカテゴリ = PIM の最新の正しい版（訂正済み）

-- 共通: 有効な明細（completed の注文だけ）に、カテゴリと返品を付けたもの
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_valid_lines` AS
WITH current_category AS (
  SELECT product_id, category AS current_category
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_true_version AND valid_to IS NULL
),
refunds AS (
  SELECT order_id, line_number, SUM(return_quantity) AS return_quantity, SUM(refund_amount) AS refund_amount
  FROM `${PROJECT_ID}.truth.gen_oms_returns`
  GROUP BY order_id, line_number
)
SELECT
  o.order_id,
  o.ga_client_id,
  o.ordered_at,
  o.order_date,
  l.line_number,
  l.product_id,
  l.quantity,
  l.unit_price,
  l.line_amount,
  l.category_at_order,
  c.current_category,
  COALESCE(r.return_quantity, 0) AS return_quantity,
  COALESCE(r.refund_amount, 0) AS refund_amount
FROM `${PROJECT_ID}.truth.gen_oms_orders` AS o
JOIN `${PROJECT_ID}.truth.gen_oms_order_lines` AS l USING (order_id)
JOIN current_category AS c USING (product_id)
LEFT JOIN refunds AS r USING (order_id, line_number)
WHERE o.in_oms AND o.order_status = 'completed';

-- 共通: 端末 → 人物（ランクは最初の会員 ID のランク）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_device_person` AS
SELECT
  d.user_pseudo_id,
  d.person_id,
  m.member_id AS primary_member_id,
  m.member_rank AS person_rank
FROM (
  SELECT DISTINCT user_pseudo_id, person_id
  FROM `${PROJECT_ID}.truth.gen_crm_member_devices`
) AS d
JOIN `${PROJECT_ID}.truth.gen_crm_members` AS m
  ON m.person_id = d.person_id AND m.is_primary_member;

-- 共通: GA4 のセッション（user_pseudo_id × ga_session_id）と開始時刻
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_ga4_sessions` AS
WITH ev AS (
  SELECT
    user_pseudo_id,
    event_timestamp,
    (SELECT ep.value.int_value FROM UNNEST(event_params) AS ep WHERE ep.key = 'ga_session_id') AS ga_session_id
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
    AND user_pseudo_id IS NOT NULL
    AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
)
SELECT
  user_pseudo_id,
  ga_session_id,
  TIMESTAMP_MICROS(MIN(event_timestamp)) AS session_start_at
FROM ev
WHERE ga_session_id IS NOT NULL
GROUP BY user_pseudo_id, ga_session_id;

-- 共通: GA4 の商品閲覧（view_item）を、端末 × 商品で1行にしたもの
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.gen_ga4_item_views` AS
SELECT
  user_pseudo_id,
  i.item_id,
  TIMESTAMP_MICROS(MIN(event_timestamp)) AS first_viewed_at
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`, UNNEST(items) AS i
WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20210131'
  AND event_name = 'view_item'
  AND user_pseudo_id IS NOT NULL
  AND user_pseudo_id NOT IN ('', '<Other>', '(not set)')
  AND i.item_id IS NOT NULL
  AND i.item_id NOT IN ('', '<Other>', '(not set)')
GROUP BY user_pseudo_id, i.item_id;

-- K1: 2020-12 のカテゴリ別日次売上（現在のカテゴリ）
-- 罠: 計測漏れ（GA4 にない注文）・テスト注文（GA4 にだけある / cancelled）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_k1` AS
SELECT
  order_date,
  current_category AS category,
  SUM(line_amount) AS sales_amount
FROM `${PROJECT_ID}.truth.gen_valid_lines`
WHERE order_date BETWEEN DATE '2020-12-01' AND DATE '2020-12-31'
GROUP BY order_date, category;

-- K2: カテゴリ別の「閲覧 → 購入」CVR（期間全体、端末 = user_pseudo_id 単位、現在のカテゴリ）
--   閲覧ユーザー = そのカテゴリの商品の view_item がある端末
--   購入ユーザー = 閲覧ユーザーのうち、そのカテゴリの商品を OMS で買った端末（ga_client_id）
-- 罠: GA4 の purchase で数えると、テスト注文を含み、計測漏れを落とす
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_k2` AS
WITH current_category AS (
  SELECT product_id, category
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_true_version AND valid_to IS NULL
),
viewers AS (
  SELECT DISTINCT c.category, v.user_pseudo_id
  FROM `${PROJECT_ID}.truth.gen_ga4_item_views` AS v
  JOIN current_category AS c ON c.product_id = v.item_id
),
purchasers AS (
  SELECT DISTINCT current_category AS category, ga_client_id AS user_pseudo_id
  FROM `${PROJECT_ID}.truth.gen_valid_lines`
)
SELECT
  v.category,
  COUNT(*) AS viewers,
  COUNT(p.user_pseudo_id) AS purchasers,
  ROUND(SAFE_DIVIDE(COUNT(p.user_pseudo_id), COUNT(*)), 6) AS cvr
FROM viewers AS v
LEFT JOIN purchasers AS p USING (category, user_pseudo_id)
GROUP BY v.category;

-- G1: 会員ランク別の、返品を差し引いた純売上（期間全体。会員でない端末の注文は non_member）
-- 罠: 明細 × 返品の fan-out、同じ端末が2会員 ID に紐づく（フェーズ B の問い）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_g1` AS
SELECT
  COALESCE(dp.person_rank, 'non_member') AS member_rank,
  SUM(l.line_amount) AS gross_sales,
  SUM(l.refund_amount) AS refund_amount,
  SUM(l.line_amount) - SUM(l.refund_amount) AS net_sales,
  COUNT(DISTINCT l.order_id) AS orders,
  COUNT(DISTINCT dp.person_id) AS persons
FROM `${PROJECT_ID}.truth.gen_valid_lines` AS l
LEFT JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp
  ON dp.user_pseudo_id = l.ga_client_id
GROUP BY member_rank;

-- G2: 1注文あたりの平均点数（数量の合計 / 注文数）と平均注文額（売上 / 注文数）（期間全体）
-- 罠: 注文と明細の粒度の混在（明細に JOIN してから AVG する）、total_amount の税・送料
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_g2` AS
SELECT
  COUNT(DISTINCT order_id) AS orders,
  SUM(quantity) AS items,
  SUM(line_amount) AS sales_amount,
  ROUND(SUM(quantity) / COUNT(DISTINCT order_id), 4) AS avg_items_per_order,
  ROUND(SUM(line_amount) / COUNT(DISTINCT order_id), 2) AS avg_order_value
FROM `${PROJECT_ID}.truth.gen_valid_lines`;

-- T1: 2021-01 の売上を、購入した時点のカテゴリで集計
-- 罠: カテゴリの付け替え（現在のカテゴリで集計する）、訂正前の誤ったカテゴリ
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_t1` AS
SELECT
  category_at_order AS category,
  SUM(line_amount) AS sales_amount
FROM `${PROJECT_ID}.truth.gen_valid_lines`
WHERE order_date BETWEEN DATE '2021-01-01' AND DATE '2021-01-31'
GROUP BY category;

-- T2: 価格改定の前後で、同じ商品の販売数量はどう変わったか（改定がある商品ごと）
--   前 = 2020-11-01 〜 改定日の前日、後 = 改定日 〜 2021-01-31。日数が違うので1日あたりも出す
--   販売数量 = 有効な注文の数量（返品は差し引かない）
-- 罠: 価格改定、あとから届く訂正（訂正前の 10 倍の価格を改定と取り違える、履歴の重複で数量が膨らむ）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_t2` AS
WITH true_versions AS (
  SELECT
    product_id,
    valid_from,
    list_price,
    LAG(list_price) OVER (PARTITION BY product_id ORDER BY valid_from) AS prev_price
  FROM `${PROJECT_ID}.truth.gen_pim_history`
  WHERE is_true_version
),
changes AS (
  SELECT
    product_id,
    valid_from AS price_changed_at,
    DATE(valid_from, 'America/Los_Angeles') AS price_changed_on,
    prev_price AS price_before,
    list_price AS price_after
  FROM true_versions
  WHERE prev_price IS NOT NULL AND list_price != prev_price
),
sales AS (
  SELECT
    c.product_id,
    SUM(IF(l.ordered_at < c.price_changed_at, l.quantity, 0)) AS quantity_before,
    SUM(IF(l.ordered_at >= c.price_changed_at, l.quantity, 0)) AS quantity_after
  FROM changes AS c
  LEFT JOIN `${PROJECT_ID}.truth.gen_valid_lines` AS l USING (product_id)
  GROUP BY c.product_id
),
joined AS (
  SELECT
    c.product_id,
    c.price_changed_on,
    c.price_before,
    c.price_after,
    COALESCE(s.quantity_before, 0) AS quantity_before,
    COALESCE(s.quantity_after, 0) AS quantity_after,
    DATE_DIFF(c.price_changed_on, DATE '2020-11-01', DAY) AS days_before,
    DATE_DIFF(DATE '2021-02-01', c.price_changed_on, DAY) AS days_after
  FROM changes AS c
  LEFT JOIN sales AS s USING (product_id)
)
SELECT
  *,
  ROUND(SAFE_DIVIDE(quantity_before, days_before), 4) AS avg_daily_quantity_before,
  ROUND(SAFE_DIVIDE(quantity_after, days_after), 4) AS avg_daily_quantity_after
FROM joined;

-- R1: 名寄せ後の会員（人物）単位で、最初の購入までの平均セッション数（端末をまたいで数える）
--   対象 = 有効な注文がある人物。セッション = 人物のすべての端末の、開始が最初の注文の時刻以前のもの（購入したセッションを含む）
-- 罠: 複数端末（端末単位で数える）、同じ人物の2会員 ID、紐づけの linked_at で絞る
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_r1` AS
WITH person_first_order AS (
  SELECT dp.person_id, MIN(l.ordered_at) AS first_ordered_at
  FROM `${PROJECT_ID}.truth.gen_valid_lines` AS l
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp ON dp.user_pseudo_id = l.ga_client_id
  GROUP BY dp.person_id
),
person_sessions AS (
  SELECT dp.person_id, s.user_pseudo_id, s.ga_session_id, s.session_start_at
  FROM `${PROJECT_ID}.truth.gen_ga4_sessions` AS s
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp USING (user_pseudo_id)
),
per_person AS (
  SELECT
    f.person_id,
    COUNT(s.ga_session_id) AS sessions_to_first_purchase
  FROM person_first_order AS f
  LEFT JOIN person_sessions AS s
    ON s.person_id = f.person_id
    AND s.session_start_at <= f.first_ordered_at
  GROUP BY f.person_id
)
SELECT
  COUNT(*) AS persons,
  SUM(sessions_to_first_purchase) AS sessions,
  ROUND(AVG(sessions_to_first_purchase), 4) AS avg_sessions_to_first_purchase
FROM per_person;

-- R2: 商品 X を買った会員（人物）が、次に買った商品トップ5
--   X = 「最初に X を買った注文の、次の注文」に X 以外の商品がある人物が最も多い商品（同数なら product_id 順）
--   次に買った商品 = その次の注文の商品（X は除く）。人物数の多い順、同数なら product_id 順
-- 罠: 端末をまたぐ購入（端末単位だと次の注文が見えない）、後から判明する紐づけ
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_r2` AS
WITH person_lines AS (
  SELECT dp.person_id, l.order_id, l.ordered_at, l.product_id
  FROM `${PROJECT_ID}.truth.gen_valid_lines` AS l
  JOIN `${PROJECT_ID}.truth.gen_device_person` AS dp ON dp.user_pseudo_id = l.ga_client_id
),
person_orders AS (
  SELECT
    person_id,
    order_id,
    ROW_NUMBER() OVER (PARTITION BY person_id ORDER BY ordered_at, order_id) AS seq
  FROM (SELECT DISTINCT person_id, order_id, ordered_at FROM person_lines)
),
lines_seq AS (
  SELECT l.person_id, l.product_id, o.seq
  FROM person_lines AS l
  JOIN person_orders AS o USING (person_id, order_id)
),
first_buy AS (
  SELECT person_id, product_id, MIN(seq) AS first_seq
  FROM lines_seq
  GROUP BY person_id, product_id
),
next_items AS (
  SELECT DISTINCT
    f.product_id AS anchor_product_id,
    f.person_id,
    n.product_id AS next_product_id
  FROM first_buy AS f
  JOIN lines_seq AS n
    ON n.person_id = f.person_id
    AND n.seq = f.first_seq + 1
  WHERE n.product_id != f.product_id
),
anchor AS (
  SELECT anchor_product_id, COUNT(DISTINCT person_id) AS anchor_persons
  FROM next_items
  GROUP BY anchor_product_id
  ORDER BY anchor_persons DESC, anchor_product_id
  LIMIT 1
),
ranked AS (
  SELECT
    n.anchor_product_id,
    n.next_product_id AS product_id,
    COUNT(DISTINCT n.person_id) AS persons
  FROM next_items AS n
  JOIN anchor AS a USING (anchor_product_id)
  GROUP BY n.anchor_product_id, n.next_product_id
),
numbered AS (
  SELECT
    r.*,
    ROW_NUMBER() OVER (ORDER BY r.persons DESC, r.product_id) AS rank_no
  FROM ranked AS r
)
SELECT
  n.anchor_product_id,
  ai.item_name AS anchor_product_name,
  a.anchor_persons,
  n.rank_no,
  n.product_id,
  pi.item_name AS product_name,
  n.persons
FROM numbered AS n
JOIN anchor AS a USING (anchor_product_id)
JOIN `${PROJECT_ID}.truth.gen_ga4_items` AS ai ON ai.item_id = n.anchor_product_id
JOIN `${PROJECT_ID}.truth.gen_ga4_items` AS pi ON pi.item_id = n.product_id
WHERE n.rank_no <= 5;
