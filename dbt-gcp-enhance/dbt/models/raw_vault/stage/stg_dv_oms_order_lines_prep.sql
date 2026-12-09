{{ config(schema='raw_vault', materialized='view', tags=['raw_vault']) }}

-- OMS の注文明細に、注文ヘッダの ordered_at を付けたもの（stg_dv_oms_order_lines の ldts に使う）
select
    l.order_id,
    l.line_number,
    l.product_id,
    l.quantity,
    l.unit_price,
    l.line_amount,
    o.ordered_at
from {{ ref('stg_oms_order_lines') }} as l
left join {{ ref('stg_oms_orders') }} as o using (order_id)
