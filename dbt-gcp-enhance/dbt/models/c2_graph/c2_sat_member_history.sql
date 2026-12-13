{{ config(schema='c2_graph', materialized='view', tags=['c2_graph', 'public']) }}

-- 会員の Satellite（raw_vault.sat_member。CRM の会員）の履歴 view。1行 = 1会員 ID × 届いた時点
-- ledts は同じ会員 ID の次の行の ldts（その行の内容が次の行で置き換えられた時刻）。最新の行は NULL
select
    hk_member_h,
    ldts,
    lead(ldts) over (partition by hk_member_h order by ldts) as ledts,
    email_hash,
    member_rank,
    registered_at
from {{ ref('sat_member') }}
