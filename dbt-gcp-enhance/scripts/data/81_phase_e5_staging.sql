-- フェーズ E5（モデリング: staging と Mart。notes#161）
-- dbt の staging のうち view のもの（src を読む）を、同じ中身のテーブル e5_stg_* に写す
-- 評価用の SA（sa-eval）は src を読めないため、view のままだと Gemini が読めない。罠（テスト注文・計測漏れ等）は残したまま

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_crm_member_devices` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_crm_member_devices`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_crm_members` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_crm_members`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_oms_order_lines` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_oms_order_lines`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_oms_orders` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_oms_orders`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_oms_returns` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_oms_returns`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_pim_product_history` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_pim_product_history`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_pim_product_versions` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_pim_product_versions`;

CREATE OR REPLACE TABLE `${PROJECT_ID}.c1_star.e5_stg_pim_products` AS SELECT * FROM `${PROJECT_ID}.c1_star.stg_pim_products`;
