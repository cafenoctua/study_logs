-- フェーズ E2 改（cafenoctua/notes#165）の正解 truth_n1〜truth_n8。紹介の連鎖（可変長）をたどる問い
-- e2a_*（中身は e2b・e2c と同じ）から作る。紹介は木（被紹介者の紹介者は1人）なので、会員の深さは1通りに決まる
-- 起点 = 紹介者のいない会員（深さ 0）。売上 = キャンセルされていない注文の明細の line_amount の合計

CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.e2r_depth` AS
WITH RECURSIVE d AS (
  SELECT person_key, person_key AS root_person_key, 0 AS depth FROM `${PROJECT_ID}.c1_star.e2a_members` m
  WHERE NOT EXISTS (SELECT 1 FROM `${PROJECT_ID}.c1_star.e2a_referrals` r WHERE r.referred_person_key = m.person_key)
  UNION ALL
  SELECT r.referred_person_key, d.root_person_key, d.depth + 1
  FROM d JOIN `${PROJECT_ID}.c1_star.e2a_referrals` r ON r.referrer_person_key = d.person_key
)
SELECT * FROM d;

CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.e2r_person_sales` AS
SELECT o.person_key, COUNT(DISTINCT o.order_id) AS orders, SUM(l.line_amount) AS sales_amount
FROM `${PROJECT_ID}.c1_star.e2a_orders` o JOIN `${PROJECT_ID}.c1_star.e2a_order_lines` l USING (order_id)
WHERE NOT o.is_cancelled AND o.person_key IS NOT NULL GROUP BY 1;

-- N1: 起点ごとに、連鎖でたどれる会員の数（起点を含まない）の上位5
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n1` AS
SELECT ROW_NUMBER() OVER (ORDER BY members DESC, root_person_key) AS rank_no, root_person_key, members
FROM (SELECT root_person_key, COUNTIF(depth > 0) AS members FROM `${PROJECT_ID}.truth.e2r_depth` GROUP BY 1)
QUALIFY rank_no <= 5;

-- N2: 連鎖の最大の深さ
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n2` AS
SELECT MAX(depth) AS max_depth FROM `${PROJECT_ID}.truth.e2r_depth`;

-- N3: 深さ別の会員数と売上
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n3` AS
SELECT d.depth, COUNT(*) AS members, ROUND(COALESCE(SUM(s.sales_amount), 0), 2) AS sales_amount
FROM `${PROJECT_ID}.truth.e2r_depth` d LEFT JOIN `${PROJECT_ID}.truth.e2r_person_sales` s USING (person_key)
GROUP BY 1;

-- N4: 起点ごとの、連鎖内（起点を含む）の売上の合計の上位5
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n4` AS
SELECT ROW_NUMBER() OVER (ORDER BY sales_amount DESC, root_person_key) AS rank_no, root_person_key, sales_amount
FROM (
  SELECT d.root_person_key, ROUND(SUM(s.sales_amount), 2) AS sales_amount
  FROM `${PROJECT_ID}.truth.e2r_depth` d JOIN `${PROJECT_ID}.truth.e2r_person_sales` s USING (person_key) GROUP BY 1
)
QUALIFY rank_no <= 5;

-- N5: 直接紹介した会員が3人以上いる会員の数と、その会員たちが直接紹介した会員の売上の合計
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n5` AS
WITH big AS (
  SELECT referrer_person_key FROM `${PROJECT_ID}.c1_star.e2a_referrals` GROUP BY 1 HAVING COUNT(*) >= 3
)
SELECT (SELECT COUNT(*) FROM big) AS referrers,
  ROUND(COALESCE(SUM(s.sales_amount), 0), 2) AS sales_amount
FROM `${PROJECT_ID}.c1_star.e2a_referrals` r JOIN big USING (referrer_person_key)
LEFT JOIN `${PROJECT_ID}.truth.e2r_person_sales` s ON s.person_key = r.referred_person_key;

-- N6: 誰かの2段先（紹介した会員が紹介した会員）にあたる会員の、会員ランク別の人数
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n6` AS
SELECT m.member_rank, COUNT(DISTINCT r2.referred_person_key) AS members
FROM `${PROJECT_ID}.c1_star.e2a_referrals` r1
JOIN `${PROJECT_ID}.c1_star.e2a_referrals` r2 ON r2.referrer_person_key = r1.referred_person_key
JOIN `${PROJECT_ID}.c1_star.e2a_members` m ON m.person_key = r2.referred_person_key
GROUP BY 1;

-- N7: ランクが gold か platinum の会員から、1〜3段の紹介でたどれる会員の数（重複は1人）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n7` AS
WITH RECURSIVE t AS (
  SELECT r.referred_person_key AS person_key, 1 AS hop
  FROM `${PROJECT_ID}.c1_star.e2a_referrals` r JOIN `${PROJECT_ID}.c1_star.e2a_members` m ON m.person_key = r.referrer_person_key
  WHERE m.member_rank IN ('gold', 'platinum')
  UNION ALL
  SELECT r.referred_person_key, t.hop + 1 FROM t JOIN `${PROJECT_ID}.c1_star.e2a_referrals` r ON r.referrer_person_key = t.person_key
  WHERE t.hop < 3
)
SELECT COUNT(DISTINCT person_key) AS members FROM t;

-- N8: 深さ 1〜3 の会員について、深さ別の人数と、1人あたりの注文数の平均（注文がない人は 0。小数4桁）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_n8` AS
SELECT d.depth, COUNT(*) AS persons, ROUND(AVG(COALESCE(s.orders, 0)), 4) AS avg_orders
FROM `${PROJECT_ID}.truth.e2r_depth` d LEFT JOIN `${PROJECT_ID}.truth.e2r_person_sales` s USING (person_key)
WHERE d.depth BETWEEN 1 AND 3 GROUP BY 1;
