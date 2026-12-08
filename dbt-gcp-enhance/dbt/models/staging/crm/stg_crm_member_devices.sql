-- フェーズ B（--vars '{phase_b: true}'）でだけ有効
select
    concat(member_id, '|', user_pseudo_id) as member_device_id,
    member_id,
    user_pseudo_id,
    linked_at
from {{ source('src', 'crm_member_devices') }}
