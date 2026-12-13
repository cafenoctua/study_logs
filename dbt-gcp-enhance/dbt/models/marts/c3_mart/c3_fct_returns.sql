-- 返品。nh_link_return（1行 = 1返品）に注文・商品の ID を付け、端末・人物は c3_fct_orders から引く
-- order_line_id（order_id-line_number）・return_date（returned_at の America/Los_Angeles の日付）は staging と同じ式
with returns as (
    select
        r.return_id,
        o.order_id,
        r.line_number,
        p.product_id,
        r.returned_at,
        r.return_quantity,
        r.refund_amount
    from {{ ref('nh_link_return') }} as r
    inner join {{ ref('hub_order') }} as o on o.hk_order_h = r.hk_order_h
    inner join {{ ref('hub_product') }} as p on p.hk_product_h = r.hk_product_h
),

orders as (
    select order_id, user_pseudo_id, person_key from {{ ref('c3_fct_orders') }}
)

select
    r.return_id,
    concat(r.order_id, '-', cast(r.line_number as string)) as order_line_id,
    r.order_id,
    r.product_id,
    o.user_pseudo_id,
    o.person_key,
    r.returned_at,
    date(r.returned_at, 'America/Los_Angeles') as return_date,
    r.return_quantity,
    r.refund_amount
from returns as r
inner join orders as o using (order_id)
