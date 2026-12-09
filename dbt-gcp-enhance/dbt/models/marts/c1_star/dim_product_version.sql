-- 商品の版。dim_product_scd2 のうち、最後に届いた内容の行（dbt_valid_to IS NULL）だけを残す
-- previous_list_price は同じ商品の1つ前の版（valid_from の順）の定価
select
    product_version_key,
    product_id,
    category,
    list_price,
    lag(list_price) over (partition by product_id order by valid_from) as previous_list_price,
    valid_from,
    valid_to,
    recorded_at
from {{ ref('dim_product_scd2') }}
where dbt_valid_to is null
