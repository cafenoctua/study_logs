{{ config(schema='c2_graph', materialized='view', tags=['c2_graph', 'public']) }}

-- 注文の Satellite（raw_vault.sat_order）の履歴 view。1行 = 1注文 × 届いた時点
-- ledts は同じ注文の次の行の ldts（その行の内容が次の行で置き換えられた時刻）。最新の行は NULL
select
    hk_order_h,
    ldts,
    lead(ldts) over (partition by hk_order_h order by ldts) as ledts,
    ordered_at,
    order_date,
    order_status,
    currency,
    merchandise_amount,
    shipping_fee,
    tax_amount,
    total_amount
from {{ ref('sat_order') }}
