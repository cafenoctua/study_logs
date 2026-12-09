-- 商品の現在の状態。hub_product + sat_product_state（PIM の pim_products）の、商品ごとに ldts が最大の行
select
    h.product_id,
    s.product_name,
    s.category,
    s.list_price,
    s.updated_at
from {{ ref('sat_product_state') }} as s
inner join {{ ref('hub_product') }} as h using (hk_product_h)
qualify row_number() over (partition by s.hk_product_h order by s.ldts desc) = 1
