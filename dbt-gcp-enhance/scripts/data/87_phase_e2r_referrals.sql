-- フェーズ E2 改（cafenoctua/notes#165）: 会員の紹介（可変長の関係）と、条件違いのテーブル3組と Graph
-- 紹介のダミー: 会員を登録順に並べ、i 番目の会員の紹介者 = floor(i/5) 番目の会員（70% だけ。残りは紹介者なし）
--   → 紹介者は必ず先に登録している。連鎖は最大でおよそ6段
-- 3組のテーブル（中身は同じ。名前の頭だけ違う）
--   e2a_*: 主キー・外部キーの制約なし、説明なし
--   e2b_*: 主キー・外部キーの制約あり（NOT ENFORCED）、説明なし。Graph（e2_graph）もこの組の上に作る
--   e2c_*: 制約なし。テーブルと列の説明に結び方を書く

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2_referrals_base` AS
WITH m AS (SELECT person_key, registered_at, ROW_NUMBER() OVER (ORDER BY registered_at, person_key) - 1 AS i FROM `${PROJECT_ID}.c1_star.dim_member`)
SELECT TO_HEX(MD5(CONCAT(c.person_key, '|', p.person_key))) AS referral_id,
  p.person_key AS referrer_person_key, c.person_key AS referred_person_key, c.registered_at AS referred_at
FROM m c JOIN m p ON p.i = DIV(c.i, 5)
WHERE c.i > 0 AND MOD(ABS(FARM_FINGERPRINT(c.person_key)), 10) < 7;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2a_members` AS SELECT person_key, member_rank, registered_at FROM `${PROJECT_ID}.c1_star.dim_member`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2a_referrals` AS SELECT * FROM `${PROJECT_ID}.c1_star.e2_referrals_base`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2a_orders` AS SELECT order_id, person_key, ordered_at, order_date, is_cancelled FROM `${PROJECT_ID}.c1_star.fct_orders`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2a_order_lines` AS SELECT order_line_id, order_id, product_id, quantity, line_amount FROM `${PROJECT_ID}.c1_star.fct_order_lines`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2a_products` AS SELECT product_id, category FROM `${PROJECT_ID}.c1_star.dim_product`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2b_members` AS SELECT person_key, member_rank, registered_at FROM `${PROJECT_ID}.c1_star.dim_member`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2b_referrals` AS SELECT * FROM `${PROJECT_ID}.c1_star.e2_referrals_base`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2b_orders` AS SELECT order_id, person_key, ordered_at, order_date, is_cancelled FROM `${PROJECT_ID}.c1_star.fct_orders`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2b_order_lines` AS SELECT order_line_id, order_id, product_id, quantity, line_amount FROM `${PROJECT_ID}.c1_star.fct_order_lines`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2b_products` AS SELECT product_id, category FROM `${PROJECT_ID}.c1_star.dim_product`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2c_members` AS SELECT person_key, member_rank, registered_at FROM `${PROJECT_ID}.c1_star.dim_member`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2c_referrals` AS SELECT * FROM `${PROJECT_ID}.c1_star.e2_referrals_base`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2c_orders` AS SELECT order_id, person_key, ordered_at, order_date, is_cancelled FROM `${PROJECT_ID}.c1_star.fct_orders`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2c_order_lines` AS SELECT order_line_id, order_id, product_id, quantity, line_amount FROM `${PROJECT_ID}.c1_star.fct_order_lines`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2c_products` AS SELECT product_id, category FROM `${PROJECT_ID}.c1_star.dim_product`;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_members` ADD PRIMARY KEY (person_key) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_referrals` ADD PRIMARY KEY (referral_id) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_orders` ADD PRIMARY KEY (order_id) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_order_lines` ADD PRIMARY KEY (order_line_id) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_products` ADD PRIMARY KEY (product_id) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_referrals` ADD CONSTRAINT fk_referrals_0 FOREIGN KEY (referrer_person_key) REFERENCES `${PROJECT_ID}.c1_star.e2b_members` (person_key) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_referrals` ADD CONSTRAINT fk_referrals_1 FOREIGN KEY (referred_person_key) REFERENCES `${PROJECT_ID}.c1_star.e2b_members` (person_key) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_orders` ADD CONSTRAINT fk_orders_0 FOREIGN KEY (person_key) REFERENCES `${PROJECT_ID}.c1_star.e2b_members` (person_key) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_order_lines` ADD CONSTRAINT fk_order_lines_0 FOREIGN KEY (order_id) REFERENCES `${PROJECT_ID}.c1_star.e2b_orders` (order_id) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_order_lines` ADD CONSTRAINT fk_order_lines_1 FOREIGN KEY (product_id) REFERENCES `${PROJECT_ID}.c1_star.e2b_products` (product_id) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_members` SET OPTIONS (description = "会員（名寄せ後の人物）。1行 = 1人。紹介は e2c_referrals、注文は e2c_orders.person_key で結ぶ");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_members` ALTER COLUMN person_key SET OPTIONS (description = "人物のキー");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_members` ALTER COLUMN member_rank SET OPTIONS (description = "会員ランク");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_members` ALTER COLUMN registered_at SET OPTIONS (description = "会員登録の時刻");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_referrals` SET OPTIONS (description = "会員の紹介。1行 = 1件の紹介（紹介者 → 被紹介者）。紹介の連鎖は、被紹介者を次の行の紹介者として何段でもたどる");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_referrals` ALTER COLUMN referrer_person_key SET OPTIONS (description = "紹介した会員。e2c_members.person_key");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_referrals` ALTER COLUMN referred_person_key SET OPTIONS (description = "紹介された会員。e2c_members.person_key");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_referrals` ALTER COLUMN referred_at SET OPTIONS (description = "紹介された時刻");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_orders` SET OPTIONS (description = "注文。1行 = 1注文。会員は person_key で e2c_members に結ぶ。明細は e2c_order_lines.order_id");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_orders` ALTER COLUMN person_key SET OPTIONS (description = "注文した会員。e2c_members.person_key。会員でない注文は NULL");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_orders` ALTER COLUMN is_cancelled SET OPTIONS (description = "キャンセルされた注文なら true");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_order_lines` SET OPTIONS (description = "注文明細。1行 = 1明細。注文は order_id で e2c_orders、商品は product_id で e2c_products に結ぶ");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_order_lines` ALTER COLUMN order_id SET OPTIONS (description = "e2c_orders.order_id");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_order_lines` ALTER COLUMN product_id SET OPTIONS (description = "e2c_products.product_id");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_order_lines` ALTER COLUMN line_amount SET OPTIONS (description = "明細の金額（税・送料を含まない）");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_products` SET OPTIONS (description = "商品。1行 = 1商品。カテゴリは現在のもの");

CREATE OR REPLACE PROPERTY GRAPH `${PROJECT_ID}.c1_star.e2_graph`
  NODE TABLES (
    `${PROJECT_ID}.c1_star.e2b_members` AS Member KEY (person_key) LABEL Member PROPERTIES (person_key, member_rank, registered_at),
    `${PROJECT_ID}.c1_star.e2b_orders` AS `Order` KEY (order_id) LABEL `Order` PROPERTIES (order_id, person_key, ordered_at, order_date, is_cancelled),
    `${PROJECT_ID}.c1_star.e2b_products` AS Product KEY (product_id) LABEL Product PROPERTIES (product_id, category)
  )
  EDGE TABLES (
    `${PROJECT_ID}.c1_star.e2b_referrals` AS Referred KEY (referral_id)
      SOURCE KEY (referrer_person_key) REFERENCES Member (person_key)
      DESTINATION KEY (referred_person_key) REFERENCES Member (person_key)
      LABEL REFERRED PROPERTIES (referred_at),
    `${PROJECT_ID}.c1_star.e2b_orders` AS Placed KEY (order_id)
      SOURCE KEY (person_key) REFERENCES Member (person_key)
      DESTINATION KEY (order_id) REFERENCES `Order` (order_id)
      LABEL PLACED NO PROPERTIES,
    `${PROJECT_ID}.c1_star.e2b_order_lines` AS OrderLine KEY (order_line_id)
      SOURCE KEY (order_id) REFERENCES `Order` (order_id)
      DESTINATION KEY (product_id) REFERENCES Product (product_id)
      LABEL HAS_PRODUCT PROPERTIES (quantity, line_amount)
  );
