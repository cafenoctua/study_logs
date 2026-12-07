select
    return_id,
    concat(order_id, '-', cast(line_number as string)) as order_line_id,
    order_id,
    line_number,
    product_id,
    return_quantity,
    refund_amount,
    returned_at,
    -- 日付は America/Los_Angeles で切る（GA4・OMS の order_date と同じ）
    date(returned_at, 'America/Los_Angeles') as return_date
from {{ source('src', 'oms_returns') }}
