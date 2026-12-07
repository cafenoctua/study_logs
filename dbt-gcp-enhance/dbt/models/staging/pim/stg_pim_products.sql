select
    product_id,
    product_name,
    category,
    list_price,
    updated_at
from {{ source('src', 'pim_products') }}
