-- 出どころ: dbt/analyses/c2/r1_sessions_to_first_purchase_c2_gql.sql（dbt compile したもの）
-- R1（C2: Raw Vault の上の Graph、GQL）: 名寄せ後の会員（人物）単位で、最初の購入までの平均セッション数
-- 業務の定義（人物・対象の注文・数えるセッション）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 人物 = 代表の会員（sal_member → 代表の hub_member）。端末 → 会員 → 代表の会員、の前に、注文（link_order_device）とセッション（link_device_session）をつなぐ
-- 同じ端末が同じ人物の2つの会員 ID に紐づくと同じセッション・注文が2回出るので、セッションは重複を除いて数える
with person_first_orders as (
    select person_member_id, min(ordered_at) as first_ordered_at
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (so:sat_order_history)-[]->(:hub_order)<-[]-(:link_order_device)-[]->(:hub_device)
              <-[]-(:link_member_device)-[]->(:hub_member)
              <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
        WHERE so.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (pm.member_id AS person_member_id, so.ordered_at)
    )
    group by person_member_id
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

per_person as (
    select
        f.person_member_id,
        count(s.hk_session_h) as sessions_to_first_purchase
    from person_first_orders as f
    left join person_sessions as s
        on s.person_member_id = f.person_member_id
        and s.session_start_at <= f.first_ordered_at
    group by f.person_member_id
)

select
    count(*) as persons,
    sum(sessions_to_first_purchase) as sessions,
    round(avg(sessions_to_first_purchase), 4) as avg_sessions_to_first_purchase
from per_person