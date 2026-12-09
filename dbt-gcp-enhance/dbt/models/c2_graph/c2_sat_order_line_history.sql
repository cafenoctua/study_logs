{{ config(schema='c2_graph', materialized='view', tags=['c2_graph', 'public']) }}

-- 明細の Satellite（raw_vault.sat_order_line）の履歴 view。1行 = 1明細（link_order_product）× 届いた時点
-- ledts は同じ明細の次の行の ldts（その行の内容が次の行で置き換えられた時刻）。最新の行は NULL
select
    hk_order_product_l,
    ldts,
    lead(ldts) over (partition by hk_order_product_l order by ldts) as ledts,
    quantity,
    unit_price,
    line_amount
from {{ ref('sat_order_line') }}
