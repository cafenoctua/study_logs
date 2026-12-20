-- X5（C2: Raw Vault の上の Graph、GQL）: 2回以上注文した人物の、1回目の注文のあとから2回目の注文までのセッション数（ランク別）
-- 注文 → 端末 → 会員 → 代表の会員（ランク）と、セッション → 端末 → 会員 → 代表の会員 を別の MATCH で取り、順番と時刻の範囲は SQL で出す
with person_orders as (
    select distinct person_member_id, member_rank, order_id, ordered_at
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (so:sat_order_history)-[]->(o:hub_order)<-[]-(:link_order_device)-[]->(:hub_device)
              <-[]-(:link_member_device)-[]->(:hub_member)
              <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
              <-[]-(sm:sat_member_history)
        WHERE so.ledts IS NULL AND sm.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (pm.member_id AS person_member_id, sm.member_rank, o.order_id, so.ordered_at)
    )
),

person_sessions as (
    select distinct person_member_id, hk_session_h, session_start_at
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (sa:session_attributes)-[]->(s:hub_session)<-[]-(:link_device_session)-[]->(:hub_device)
              <-[]-(:link_member_device)-[]->(:hub_member)
              <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
        COLUMNS (pm.member_id AS person_member_id, s.hk_session_h, sa.session_start_at)
    )
),

numbered as (
    select *, row_number() over (partition by person_member_id order by ordered_at, order_id) as seq
    from person_orders
),

windows as (
    select
        person_member_id,
        any_value(member_rank) as member_rank,
        max(if(seq = 1, ordered_at, null)) as first_at,
        max(if(seq = 2, ordered_at, null)) as second_at
    from numbered
    group by person_member_id
    having second_at is not null
),

per_person as (
    select
        w.person_member_id,
        w.member_rank,
        count(s.hk_session_h) as sessions_between
    from windows as w
    left join person_sessions as s
        on s.person_member_id = w.person_member_id
        and s.session_start_at > w.first_at
        and s.session_start_at <= w.second_at
    group by w.person_member_id, w.member_rank
)

select
    member_rank,
    count(*) as persons,
    sum(sessions_between) as sessions,
    round(avg(sessions_between), 4) as avg_sessions_between
from per_person
group by member_rank
