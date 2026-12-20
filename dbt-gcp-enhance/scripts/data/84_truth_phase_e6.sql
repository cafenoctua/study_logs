-- フェーズ E6（Data Vault: 時点を指定した問い。notes#162）の正解 truth_p1〜truth_p3
-- PIM の履歴（src.pim_product_history）から作る。valid_from = 版が効き始める時刻、recorded_at = その行が届いた時刻
-- 同じ商品・同じ valid_from の行があとから届き直したもの = 訂正（スターの dim_product_version は訂正前の行を残さない）
-- 「時刻 T に有効な版」= valid_from が T 以前の版のうち valid_from が最も新しいもの。同じ valid_from が複数あれば recorded_at が最も新しいもの

-- P1: いま分かっている情報で、2020-12-24 00:00 UTC に有効な版の、カテゴリ別の商品数と平均定価（小数2桁）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_p1` AS
SELECT category, COUNT(*) AS products, ROUND(AVG(list_price), 2) AS avg_list_price
FROM (
  SELECT * FROM `${PROJECT_ID}.src.pim_product_history`
  WHERE valid_from <= TIMESTAMP '2020-12-24 00:00:00+00'
  QUALIFY ROW_NUMBER() OVER (PARTITION BY product_id ORDER BY valid_from DESC, recorded_at DESC) = 1
)
GROUP BY category;

-- P2: 2020-12-24 00:00 UTC までに届いていた行だけで（それより後に届いた訂正は使わない）、2020-12-24 00:00 UTC に有効な版の、
--     カテゴリ別の商品数と平均定価（小数2桁）
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_p2` AS
SELECT category, COUNT(*) AS products, ROUND(AVG(list_price), 2) AS avg_list_price
FROM (
  SELECT * FROM `${PROJECT_ID}.src.pim_product_history`
  WHERE valid_from <= TIMESTAMP '2020-12-24 00:00:00+00' AND recorded_at <= TIMESTAMP '2020-12-24 00:00:00+00'
  QUALIFY ROW_NUMBER() OVER (PARTITION BY product_id ORDER BY valid_from DESC, recorded_at DESC) = 1
)
GROUP BY category;

-- P3: 訂正された版（同じ商品・同じ valid_from の行が2つ以上届いたもの）の数と、訂正で変わった定価の差（最後の行 − 最初の行）の合計（小数2桁）を、
--     最後に届いた行のカテゴリ別に
CREATE OR REPLACE TABLE `${PROJECT_ID}.truth.truth_p3` AS
WITH v AS (
  SELECT product_id, valid_from,
    ARRAY_AGG(STRUCT(list_price, category) ORDER BY recorded_at DESC LIMIT 1)[OFFSET(0)] AS last,
    ARRAY_AGG(list_price ORDER BY recorded_at ASC LIMIT 1)[OFFSET(0)] AS first_price,
    COUNT(*) AS n
  FROM `${PROJECT_ID}.src.pim_product_history`
  GROUP BY product_id, valid_from
)
SELECT last.category AS category, COUNT(*) AS corrected_versions, ROUND(SUM(last.list_price - first_price), 2) AS price_change
FROM v WHERE n > 1
GROUP BY category;
