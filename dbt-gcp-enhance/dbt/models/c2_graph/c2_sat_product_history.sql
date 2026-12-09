{{ config(schema='c2_graph', materialized='view', tags=['c2_graph', 'public']) }}

-- 商品の版の Satellite（raw_vault.sat_product）の履歴 view。1行 = PIM の履歴の届いた1行（版 × 届いた時点）
-- 時間の軸が2つある
--   effective_from / effective_to: PIM の版の有効期間（valid_from / valid_to）
--   ldts / ledts: その行の内容が届いた時刻と、同じ版（effective_from）の次の行で置き換えられた時刻。最新の行は ledts が NULL
select
    hk_product_h,
    valid_from as effective_from,
    valid_to as effective_to,
    ldts,
    lead(ldts) over (partition by hk_product_h, valid_from order by ldts) as ledts,
    list_price,
    category
from {{ ref('sat_product') }}
