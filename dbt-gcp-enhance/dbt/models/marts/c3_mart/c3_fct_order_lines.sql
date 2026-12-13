-- 注文明細。link_order_product + sat_order_line（明細ごとに ldts が最大の行）
-- 注文の端末・人物・時刻・キャンセルは c3_fct_orders、版は c3_dim_product_version（valid_from <= ordered_at < valid_to）から引く
with lines as (
    select
        o.order_id,
        l.line_number,
        p.product_id,
        s.quantity,
        s.unit_price,
        s.line_amount
    from {{ ref('link_order_product') }} as l
    inner join {{ ref('sat_order_line') }} as s using (hk_order_product_l)
    inner join {{ ref('hub_order') }} as o on o.hk_order_h = l.hk_order_h
    inner join {{ ref('hub_product') }} as p on p.hk_product_h = l.hk_product_h
    qualify row_number() over (partition by s.hk_order_product_l order by s.ldts desc) = 1
),

orders as (
    select order_id, user_pseudo_id, person_key, ordered_at, order_date, is_cancelled
    from {{ ref('c3_fct_orders') }}
),

-- 商品の版。版の有効期間は同じ商品の中で重ならない
product_versions as (
    select product_version_key, product_id, valid_from, valid_to
    from {{ ref('c3_dim_product_version') }}
)

select
    -- order_line_id は staging と同じ式（order_id-line_number）
    concat(l.order_id, '-', cast(l.line_number as string)) as order_line_id,
    l.order_id,
    l.line_number,
    l.product_id,
    v.product_version_key,
    o.user_pseudo_id,
    o.person_key,
    o.ordered_at,
    o.order_date,
    o.is_cancelled,
    l.quantity,
    l.unit_price,
    l.line_amount
from lines as l
inner join orders as o using (order_id)
left join product_versions as v
    on v.product_id = l.product_id
    and v.valid_from <= o.ordered_at
    and (v.valid_to is null or o.ordered_at < v.valid_to)
