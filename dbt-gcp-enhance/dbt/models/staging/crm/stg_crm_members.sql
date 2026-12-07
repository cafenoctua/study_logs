-- フェーズ B（--vars '{phase_b: true}'）でだけ有効
select
    member_id,
    email_hash,
    member_rank,
    registered_at
from {{ source('src', 'crm_members') }}
