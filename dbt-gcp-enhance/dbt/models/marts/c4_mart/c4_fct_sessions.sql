-- GA4 のセッション。C1 のスターの fct_sessions を写し、person_key だけを会員の Vault（raw_vault）から付け直す（c4_fct_orders と同じ組み方）
-- 端末の人物: 端末 → 会員（link_member_device）→ 代表の会員（sal_member）。linked_at によらずすべての紐づけを使う
-- 1端末が複数の人物に紐づいたときは代表の会員 ID の小さいほう（このデータでは 0 件）
with device_persons as (
    select d.user_pseudo_id, min(m.member_id) as person_key
    from {{ ref('link_member_device') }} as l
    inner join {{ ref('hub_device') }} as d using (hk_device_h)
    inner join {{ ref('sal_member') }} as s using (hk_member_h)
    inner join {{ ref('hub_member') }} as m on m.hk_member_h = s.hk_master_member_h
    group by d.user_pseudo_id
)

select s.* replace (p.person_key as person_key)
from {{ ref('fct_sessions') }} as s
left join device_persons as p on p.user_pseudo_id = s.user_pseudo_id
