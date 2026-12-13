-- フェーズ B（CRM の投入後）の staging。phase_b: false のときは無効
select
    concat(member_id, '|', user_pseudo_id) as member_device_id,
    member_id,
    user_pseudo_id,
    linked_at
from {{ source('src', 'crm_member_devices') }}
