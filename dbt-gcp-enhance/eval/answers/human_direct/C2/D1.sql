-- D1（C2: 公開層の外から直接）: キャンペーンは Vault にもないので GA4 の生データを読む。売上は C2 の Graph（Vault）から端末ごとに出す
with device_campaign as (
    select
        user_pseudo_id,
        array_agg(traffic_source.name order by event_timestamp limit 1)[offset(0)] as campaign
    from `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
    where _table_suffix between '20201101' and '20210131'
      and user_pseudo_id is not null
      and user_pseudo_id not in ('', '<Other>', '(not set)')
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
