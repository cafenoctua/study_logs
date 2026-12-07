{{ config(enabled=false) }}

-- TODO(M10, notes#109): フェーズ B で会員のディメンションを足す。今は無効
-- C1 では CRM の staging から直接組む（名寄せ = email_hash が同じ会員を1人にまとめる）
-- C4 では raw_vault の会員の Vault から組む
select
    member_id,
    email_hash,
    member_rank,
    registered_at
from {{ ref('stg_crm_members') }}
