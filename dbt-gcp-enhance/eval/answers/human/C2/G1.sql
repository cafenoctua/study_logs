-- 出どころ: dbt/analyses/c2/g1_member_rank_net_sales_c2_gql.sql（dbt compile したもの）
-- G1（C2: Raw Vault の上の Graph、GQL）: 会員ランク別の、返品を差し引いた純売上（期間全体）
-- 業務の定義（売上・純売上・人物・ランク・会員でない注文の扱い）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 端末 → 会員（link_member_device）→ 代表の会員（sal_member）→ 代表の会員の Satellite、を MATCH でたどる。
-- sal_member から hub_member へは2本のエッジがあるので、ラベルで本人と代表を分ける
with device_persons as (
    select distinct user_pseudo_id, person_member_id, member_rank
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (d:hub_device)<-[]-(:link_member_device)-[]->(:hub_member)
              <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
              <-[]-(sm:sat_member_history)
        WHERE sm.ledts IS NULL
        COLUMNS (d.user_pseudo_id, pm.member_id AS person_member_id, sm.member_rank)
    )
),

lines as (
    select *
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(:link_order_device)-[]->(d:hub_device)
        WHERE s.ledts IS NULL AND so.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (d.user_pseudo_id, s.line_amount, 0 AS refund_amount)
    )
),

refunds as (
    select *
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (r:nh_link_return)-[]->(:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(:link_order_device)-[]->(d:hub_device)
        WHERE so.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (d.user_pseudo_id, 0 AS line_amount, r.refund_amount)
    )
)

select
    coalesce(p.member_rank, 'non_member') as member_rank,
    sum(a.line_amount) as gross_sales,
    sum(a.refund_amount) as refund_amount,
    sum(a.line_amount) - sum(a.refund_amount) as net_sales
from (select * from lines union all select * from refunds) as a
left join device_persons as p using (user_pseudo_id)
group by member_rank
order by member_rank