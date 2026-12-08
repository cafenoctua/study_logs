-- 商品の版（有効期間ごと）。届いた履歴の行のうち、版ごとに今の正の行（最後に届いた行）だけを残す
-- dim_product_scd2（snapshot）の入力
select
    product_version_key,
    product_id,
    list_price,
    category,
    valid_from,
    valid_to,
    recorded_at
from {{ ref('stg_pim_product_history') }}
where is_current_record
