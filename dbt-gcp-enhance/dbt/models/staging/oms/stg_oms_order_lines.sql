select
    concat(order_id, '-', cast(line_number as string)) as order_line_id,
    order_id,
    line_number,
    product_id,
    quantity,
    unit_price,
    line_amount
from {{ source('src', 'oms_order_lines') }}
