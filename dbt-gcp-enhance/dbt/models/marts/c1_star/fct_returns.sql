with returns as (
    select * from {{ ref('stg_oms_returns') }}
),

-- 注文した端末の人物は fct_orders から引く
orders as (
    select order_id, user_pseudo_id, person_key from {{ ref('fct_orders') }}
)

select
    r.return_id,
    r.order_line_id,
    r.order_id,
    r.product_id,
    o.user_pseudo_id,
    o.person_key,
    r.returned_at,
    r.return_date,
    r.return_quantity,
    r.refund_amount
from returns as r
inner join orders as o using (order_id)
