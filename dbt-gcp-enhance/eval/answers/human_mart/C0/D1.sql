-- D1（C0・C1・C4: Mart に traffic_campaign を足した後）: 端末のキャンペーン = その端末の最初のセッションの traffic_campaign
with device_campaign as (
    select
        user_pseudo_id,
        array_agg(traffic_campaign order by session_start_at, session_key limit 1)[offset(0)] as campaign
    from `${PROJECT_ID}`.`c1_star`.`fct_sessions`
    group by user_pseudo_id
),

device_sales as (
    select o.user_pseudo_id, sum(l.line_amount) as sales_amount
    from `${PROJECT_ID}`.`c1_star`.`fct_orders` as o
    inner join `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l using (order_id)
    where not o.is_cancelled
    group by o.user_pseudo_id
)

select
    c.campaign,
    count(*) as devices,
    count(s.user_pseudo_id) as buyer_devices,
    coalesce(sum(s.sales_amount), 0) as sales_amount
from device_campaign as c
left join device_sales as s using (user_pseudo_id)
group by c.campaign
