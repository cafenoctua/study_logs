-- D1（C2: session_attributes に traffic_campaign を足した後）: 端末のキャンペーン = その端末の最初のセッションの traffic_campaign
with device_campaign as (
    select
        user_pseudo_id,
        array_agg(traffic_campaign order by session_start_at, hk_session_h limit 1)[offset(0)] as campaign
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (sa:session_attributes)-[]->(s:hub_session)<-[]-(:link_device_session)-[]->(d:hub_device)
        COLUMNS (d.user_pseudo_id, s.hk_session_h, sa.session_start_at, sa.traffic_campaign)
    )
    group by user_pseudo_id
),

device_sales as (
    select user_pseudo_id, sum(line_amount) as sales_amount
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(:link_order_device)-[]->(d:hub_device)
        WHERE s.ledts IS NULL AND so.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (d.user_pseudo_id, s.line_amount)
    )
    group by user_pseudo_id
)

select
    c.campaign,
    count(*) as devices,
    count(s.user_pseudo_id) as buyer_devices,
    coalesce(sum(s.sales_amount), 0) as sales_amount
from device_campaign as c
left join device_sales as s using (user_pseudo_id)
group by c.campaign
