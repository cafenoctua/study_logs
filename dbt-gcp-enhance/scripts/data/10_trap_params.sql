-- 罠のパラメータ（notes#117）。割合を変えたいときは、ここを書き換えて全体を流し直す
-- 乱数は使わない。各行は「hash_salt + 用途 + GA4 の実キー」の FARM_FINGERPRINT から決まる
-- hash_salt を変えると、同じ割合のまま別の抽選結果になる

CREATE OR REPLACE TABLE `${PROJECT_ID}.src.trap_params` AS
SELECT
  'v1' AS hash_salt,

  -- CRM（会員）
  0.30 AS crm_member_rate,             -- 会員になっている user_pseudo_id の割合
  1.5 AS crm_avg_devices_per_member,   -- 1会員（人物）あたりの平均端末数
  0.02 AS crm_duplicate_member_rate,   -- 同じ人物が2つの会員 ID を持つ割合（人物あたり）
  0.20 AS crm_late_link_rate,          -- 端末との紐づけが後から判明する割合（紐づけあたり）

  -- OMS（受注・明細・返品）
  0.05 AS oms_unmeasured_rate,         -- GA4 で計測漏れした注文の割合（OMS の注文あたり）
  0.01 AS oms_test_order_rate,         -- テスト注文の割合（GA4 の transaction_id あたり）
  0.08 AS oms_partial_return_rate,     -- 部分返品がある注文の割合（有効な注文あたり）
  0.10 AS oms_amount_mismatch_rate,    -- 税・送料で GA4 と金額がずれる注文の割合（OMS の注文あたり）

  -- PIM（商品マスタ）
  0.20 AS pim_price_change_rate,       -- 期間中に価格改定がある商品の割合
  0.05 AS pim_category_change_rate,    -- 期間中にカテゴリの付け替えがある商品の割合
  0.02 AS pim_late_correction_rate     -- 履歴の1行に、あとから訂正が届く商品の割合
;
