-- 会員（名寄せ後の人物）。1行 = 1人物。CRM の staging から直接組む（C3・C4 は raw_vault.sal_member から組む）
-- 代表の会員 ID（person_key）: 同じ email_hash の会員 ID のうち registered_at が最も早いもの（同時刻なら member_id の小さいほう）。
-- email_hash が NULL の会員 ID はほかとまとめず自分自身を代表にする（raw_vault.sal_member と同じ）
-- 人物の属性（email_hash・member_rank・registered_at）は代表の会員 ID の値
-- 会員 ID の数は同じ代表を指す会員 ID の数、端末の数はその会員 ID に紐づく端末の重複なしの数
with members as (
    select
        member_id,
        email_hash,
        member_rank,
        registered_at,
        first_value(member_id) over (
            partition by coalesce(email_hash, concat('member_id:', member_id))
            order by registered_at, member_id
        ) as person_key
    from {{ ref('stg_crm_members') }}
),

person_members as (
    select person_key, count(*) as member_id_count
    from members
    group by person_key
),

person_devices as (
    select m.person_key, count(distinct d.user_pseudo_id) as device_count
    from {{ ref('stg_crm_member_devices') }} as d
    inner join members as m using (member_id)
    group by m.person_key
)

select
    m.member_id as person_key,
    m.email_hash,
    m.member_rank,
    m.registered_at,
    pm.member_id_count,
    coalesce(pd.device_count, 0) as device_count
from members as m
inner join person_members as pm on pm.person_key = m.member_id
left join person_devices as pd on pd.person_key = m.member_id
