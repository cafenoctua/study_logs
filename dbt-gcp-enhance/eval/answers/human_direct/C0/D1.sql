-- D1（C0・C1・C4: 公開層の外から直接）: キャンペーンは Mart にも staging にもないので、GA4 の生データを読む
-- 端末のキャンペーン = 期間中で最初のイベントの traffic_source.name。売上は Mart の注文・明細から端末ごとに出して付ける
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
