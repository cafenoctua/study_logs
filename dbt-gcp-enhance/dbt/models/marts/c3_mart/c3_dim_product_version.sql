-- 商品の版。sat_product（PIM の履歴の届いた行）を、版（hk_product_h × valid_from）ごとに ldts が最大の行に絞る
-- （あとから届いた訂正が勝つ。c1_star.dim_product_scd2 の dbt_valid_to IS NULL の行と同じ）
-- product_version_key は stg_pim_product_history と同じ式（product_id|valid_from の America/Los_Angeles の日付）
-- previous_list_price は同じ商品の1つ前の版（valid_from の順）の定価
with versions as (
    select
        h.product_id,
        s.category,
        s.list_price,
        s.valid_from,
        s.valid_to,
        s.ldts as recorded_at
    from {{ ref('sat_product') }} as s
    inner join {{ ref('hub_product') }} as h using (hk_product_h)
    qualify row_number() over (partition by s.hk_product_h, s.valid_from order by s.ldts desc) = 1
)

select
    concat(product_id, '|', format_timestamp('%Y%m%d', valid_from, 'America/Los_Angeles')) as product_version_key,
    product_id,
    category,
    list_price,
    lag(list_price) over (partition by product_id order by valid_from) as previous_list_price,
    valid_from,
    valid_to,
    recorded_at
from versions
