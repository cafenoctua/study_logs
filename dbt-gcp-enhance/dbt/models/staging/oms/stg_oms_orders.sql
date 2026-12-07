select
    order_id,
    -- OMS の ga_client_id は GA4 の user_pseudo_id と同じ値
    ga_client_id as user_pseudo_id,
    ordered_at,
    order_date,
    order_status,
    order_status = 'cancelled' as is_cancelled,
    currency,
    merchandise_amount,
    shipping_fee,
    tax_amount,
    total_amount
from {{ source('src', 'oms_orders') }}
