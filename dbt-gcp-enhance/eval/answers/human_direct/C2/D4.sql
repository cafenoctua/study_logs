-- D4（C2: 公開層の中で解ける）: 税額・送料は Graph のノード sat_order_history（c2_sat_order_history）のプロパティにある。人物とランクも Graph でたどる
with person_orders as (
    select distinct order_id, hk_order_h, member_rank, tax_amount, shipping_fee
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (so:sat_order_history)-[]->(o:hub_order)<-[]-(:link_order_device)-[]->(:hub_device)
              <-[]-(:link_member_device)-[]->(:hub_member)
              <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)
              <-[]-(sm:sat_member_history)
        WHERE so.ledts IS NULL AND sm.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (o.order_id, o.hk_order_h, sm.member_rank, so.tax_amount, so.shipping_fee)
    )
)

select
    p.member_rank,
    count(*) as orders,
    sum(p.tax_amount) as tax_amount,
    sum(p.shipping_fee) as shipping_fee,
    round(sum(p.shipping_fee) / count(*), 2) as shipping_fee_per_order
from person_orders as p
group by p.member_rank
