-- フェーズ B（CRM の投入後）の staging。phase_b: false のときは無効
select
    member_id,
    email_hash,
    member_rank,
    registered_at
from {{ source('src', 'crm_members') }}
