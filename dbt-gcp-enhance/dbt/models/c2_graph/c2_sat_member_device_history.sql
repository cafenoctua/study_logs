{{ config(schema='c2_graph', materialized='view', tags=['c2_graph', 'public']) }}

-- 会員と端末の紐づけの Satellite（raw_vault.sat_member_device）の履歴 view。1行 = 1会員 × 1端末 × 届いた時点
-- ledts は同じ組の次の行の ldts（その行の内容が次の行で置き換えられた時刻）。最新の行は NULL
select
    hk_member_device_l,
    ldts,
    lead(ldts) over (partition by hk_member_device_l order by ldts) as ledts,
    linked_at
from {{ ref('sat_member_device') }}
