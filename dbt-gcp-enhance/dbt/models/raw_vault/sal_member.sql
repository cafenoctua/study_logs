{{ config(schema='raw_vault', materialized='table', tags=['raw_vault']) }}

{#-
  会員の Same-As Link（SAL）。datavault4dbt に SAL のマクロはないので手で書く
  - 1行 = 1会員 ID とその代表の会員 ID（master）。代表の会員 ID は自分自身を指す行も持つ（どの会員 ID からも代表に1回でたどれるように）
  - 同じ email_hash を持つ会員 ID を同じものとみなし、registered_at が最も早い会員 ID（同時刻なら member_id の小さいほう）を代表にする
  - email_hash が NULL の会員 ID は、ほかの会員 ID とまとめず自分自身を代表にする
  - ldts: その組が分かった時刻（本人と代表の sat_member の ldts の遅いほう）
  - 会員 ID が1つ増えると代表が入れ替わることがある（あとから届いた会員 ID のほうが registered_at が早いとき）ので、incremental にせず毎回全体から作り直す
  - 入力は Raw Vault（hub_member・sat_member）だけ
-#}
with members as (
    select h.hk_member_h, h.member_id, s.email_hash, s.registered_at, s.ldts
    from {{ ref('sat_member') }} as s
    inner join {{ ref('hub_member') }} as h using (hk_member_h)
    qualify row_number() over (partition by s.hk_member_h order by s.ldts desc) = 1
),

matched as (
    select
        hk_member_h,
        member_id,
        ldts,
        first_value(member_id) over w as master_member_id,
        first_value(hk_member_h) over w as hk_master_member_h,
        first_value(ldts) over w as master_ldts
    from members
    window w as (
        partition by coalesce(email_hash, concat('member_id:', member_id))
        order by registered_at, member_id
    )
)

select
    {{ datavault4dbt.hash(columns=['member_id', 'master_member_id'], alias='hk_member_sal') }},
    hk_member_h,
    hk_master_member_h,
    greatest(ldts, master_ldts) as ldts,
    'src.crm_members' as rsrc
from matched
