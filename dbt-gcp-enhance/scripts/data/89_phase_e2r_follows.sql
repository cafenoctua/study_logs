-- フェーズ E2 改（cafenoctua/notes#165）: 会員のフォロー（循環のある関係）
-- 登録順の最初の 3000 人だけ。各会員が、fingerprint で決めた3人をフォローする（自分は除く。相互フォローや輪ができる）
-- e2a / e2b / e2c の3組に同じ中身で置き、e2_graph に FOLLOWS のエッジを足す
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2_follows_base` AS
WITH m AS (SELECT person_key, ROW_NUMBER() OVER (ORDER BY registered_at, person_key) - 1 AS i FROM `${PROJECT_ID}.c1_star.dim_member`),
s AS (SELECT * FROM m WHERE i < 3000),
e AS (
  SELECT a.person_key AS follower_person_key, k, MOD(ABS(FARM_FINGERPRINT(CONCAT(a.person_key, '#', CAST(k AS STRING)))), 3000) AS j
  FROM s a, UNNEST([1, 2, 3]) k
)
SELECT DISTINCT TO_HEX(MD5(CONCAT(e.follower_person_key, '>', b.person_key))) AS follow_id, e.follower_person_key, b.person_key AS followee_person_key
FROM e JOIN s b ON b.i = e.j WHERE b.person_key != e.follower_person_key;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2a_follows` AS SELECT * FROM `${PROJECT_ID}.c1_star.e2_follows_base`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2b_follows` AS SELECT * FROM `${PROJECT_ID}.c1_star.e2_follows_base`;
CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e2c_follows` AS SELECT * FROM `${PROJECT_ID}.c1_star.e2_follows_base`;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_follows` ADD PRIMARY KEY (follow_id) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_follows` ADD CONSTRAINT fk_follows_0 FOREIGN KEY (follower_person_key) REFERENCES `${PROJECT_ID}.c1_star.e2b_members` (person_key) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2b_follows` ADD CONSTRAINT fk_follows_1 FOREIGN KEY (followee_person_key) REFERENCES `${PROJECT_ID}.c1_star.e2b_members` (person_key) NOT ENFORCED;
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_follows` SET OPTIONS (description = "会員のフォロー。1行 = 1件（フォローした会員 → フォローされた会員）。相互フォローや輪があるので、たどるときは同じ会員に戻ってくる");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_follows` ALTER COLUMN follower_person_key SET OPTIONS (description = "フォローした会員。e2c_members.person_key");
ALTER TABLE `${PROJECT_ID}.c1_star.e2c_follows` ALTER COLUMN followee_person_key SET OPTIONS (description = "フォローされた会員。e2c_members.person_key");

-- e2_graph を FOLLOWS のエッジ付きで作り直す（87 の Graph と同じ + FOLLOWS）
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
    `${PROJECT_ID}.c1_star.e2b_follows` AS Follows KEY (follow_id)
      SOURCE KEY (follower_person_key) REFERENCES Member (person_key)
      DESTINATION KEY (followee_person_key) REFERENCES Member (person_key)
      LABEL FOLLOWS NO PROPERTIES,
    `${PROJECT_ID}.c1_star.e2b_orders` AS Placed KEY (order_id)
      SOURCE KEY (person_key) REFERENCES Member (person_key)
      DESTINATION KEY (order_id) REFERENCES `Order` (order_id)
      LABEL PLACED NO PROPERTIES,
    `${PROJECT_ID}.c1_star.e2b_order_lines` AS OrderLine KEY (order_line_id)
      SOURCE KEY (order_id) REFERENCES `Order` (order_id)
      DESTINATION KEY (product_id) REFERENCES Product (product_id)
      LABEL HAS_PRODUCT PROPERTIES (quantity, line_amount)
  );

