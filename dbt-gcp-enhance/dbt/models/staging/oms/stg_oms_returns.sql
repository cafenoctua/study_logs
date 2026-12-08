select
    return_id,
    concat(order_id, '-', cast(line_number as string)) as order_line_id,
    order_id,
    line_number,
    product_id,
    return_quantity,
    refund_amount,
    returned_at,
    -- returned_at の America/Los_Angeles での日付
    date(returned_at, 'America/Los_Angeles') as return_date
from {{ source('src', 'oms_returns') }}
