{{ config(schema='c2_graph', materialized='view', tags=['c2_graph', 'public']) }}

-- 商品の状態の Satellite（raw_vault.sat_product_state。PIM の商品）の履歴 view。1行 = 1商品 × 届いた時点
-- ledts は同じ商品の次の行の ldts（その行の内容が次の行で置き換えられた時刻）。最新の行は NULL
select
    hk_product_h,
    ldts,
    lead(ldts) over (partition by hk_product_h order by ldts) as ledts,
    product_name,
    category,
    list_price,
    updated_at
from {{ ref('sat_product_state') }}
