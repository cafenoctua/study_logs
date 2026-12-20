-- X2（C2: Raw Vault の上の Graph、GQL）: 会員ランク別の人物数・注文数・売上・返金額・返金率・セッション数・1人あたりセッション数
-- 人物とランク（代表の会員の Satellite）を1つの MATCH で取り、明細・返品・セッションはそれぞれ別の MATCH で人物に届かせて、SQL で集計する
-- 同じ端末が同じ人物の2会員 ID に紐づくと同じ明細・返品・セッションが2回出るので、キーで重複を除いてから数える
with person_lines as (
    select distinct person_member_id, member_rank, order_id, line_number, line_amount
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(:link_order_device)-[]->(:hub_device)<-[]-(:link_member_device)-[]->(:hub_member)
                <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
                <-[]-(sm:sat_member_history)
        WHERE s.ledts IS NULL AND so.ledts IS NULL AND sm.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (pm.member_id AS person_member_id, sm.member_rank, o.order_id, l.line_number, s.line_amount)
    )
),

person_returns as (
    select distinct person_member_id, return_id, refund_amount
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (r:nh_link_return)-[]->(:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(:link_order_device)-[]->(:hub_device)<-[]-(:link_member_device)-[]->(:hub_member)
                <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
        WHERE so.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (pm.member_id AS person_member_id, r.return_id, r.refund_amount)
    )
),

person_sessions as (
    select distinct person_member_id, hk_session_h
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:hub_session)<-[]-(:link_device_session)-[]->(:hub_device)
              <-[]-(:link_member_device)-[]->(:hub_member)
              <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
        COLUMNS (pm.member_id AS person_member_id, s.hk_session_h)
    )
),

buyers as (select distinct person_member_id, member_rank from person_lines),

sales as (
    select member_rank,
           count(distinct person_member_id) as persons,
           count(distinct order_id) as orders,
           sum(line_amount) as gross_sales
    from person_lines
    group by member_rank
),

refunds as (
    select b.member_rank, sum(r.refund_amount) as refund_amount
    from person_returns as r
    inner join buyers as b using (person_member_id)
    group by b.member_rank
),

sessions as (
    select b.member_rank, count(*) as sessions
    from person_sessions as s
    inner join buyers as b using (person_member_id)
    group by b.member_rank
)

select
    s.member_rank,
    s.persons,
    s.orders,
    s.gross_sales,
    coalesce(r.refund_amount, 0) as refund_amount,
    round(safe_divide(coalesce(r.refund_amount, 0), s.gross_sales), 4) as refund_rate,
    coalesce(se.sessions, 0) as sessions,
    round(coalesce(se.sessions, 0) / s.persons, 4) as sessions_per_person
from sales as s
left join refunds as r using (member_rank)
left join sessions as se using (member_rank)
