-- 商品の現在の状態（現在のカテゴリ・定価）。注文時点の値は dim_product_scd2 で引く
select
    product_id,
    product_name,
    category,
    list_price,
    updated_at
from {{ ref('stg_pim_products') }}
