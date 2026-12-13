-- 会員（名寄せ後の人物）。1行 = 1人物。フェーズ B で会員の領域を Vault に入れたので、C1 のスターの dim_member は写さず、
-- raw_vault の会員の Vault（M9 で C3 と共有）から組む。組み方は c3_dim_member と同じ（README.md の「フェーズ B」）
-- person_key は sal_member の代表の会員 ID。人物の属性（email_hash・member_rank・registered_at）は代表の会員 ID の sat_member（会員 ID ごとに ldts が最大の行）
-- 会員 ID の数は sal_member で同じ代表を指す会員 ID の数、端末の数はその会員 ID に紐づく端末（link_member_device）の重複なしの数
with members as (
    select h.hk_member_h, h.member_id, s.email_hash, s.member_rank, s.registered_at
    from {{ ref('sat_member') }} as s
    inner join {{ ref('hub_member') }} as h using (hk_member_h)
    qualify row_number() over (partition by s.hk_member_h order by s.ldts desc) = 1
),

member_persons as (
    select s.hk_member_h, s.hk_master_member_h
    from {{ ref('sal_member') }} as s
),

person_members as (
    select hk_master_member_h, count(*) as member_id_count
    from member_persons
    group by hk_master_member_h
),

person_devices as (
    select p.hk_master_member_h, count(distinct l.hk_device_h) as device_count
    from {{ ref('link_member_device') }} as l
    inner join member_persons as p using (hk_member_h)
    group by p.hk_master_member_h
)

select
    m.member_id as person_key,
    m.email_hash,
    m.member_rank,
    m.registered_at,
    pm.member_id_count,
    coalesce(pd.device_count, 0) as device_count
from members as m
inner join person_members as pm on pm.hk_master_member_h = m.hk_member_h
left join person_devices as pd on pd.hk_master_member_h = m.hk_member_h
