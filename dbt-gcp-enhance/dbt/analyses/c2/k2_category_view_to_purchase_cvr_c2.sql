{{ config(static_analysis='off') }}
-- K2（C2: Raw Vault の上の Graph）: カテゴリ別の「閲覧 → 購入」CVR（期間全体）
-- 業務の定義（閲覧者・購入者・CVR の数え方、除外する注文、カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 閲覧は c2_graph_ga4（根 = nh_link_ga4_event_item → nh_link_ga4_event → hub_device）、
-- 明細は c2_graph_orders（根 = sat_order_line_history）、注文した端末は c2_graph_orders（根 = link_order_device）。
-- 明細の根からは link_order_device に届かない（hub_order → link_order_device は一対多）ので、GRAPH_EXPAND を3回使い、端末のハッシュキーで突き合わせる
with categories as (
    select hk_product_h, category
    from {{ ref('c2_sat_product_state_history') }}
    where ledts is null
),

viewers as (
    select distinct c.category, g.nh_link_ga4_event_hk_device_h as hk_device_h
    from GRAPH_EXPAND({{ graph_name('c2_graph_ga4') }}, start_node => 'nh_link_ga4_event_item') as g
    inner join categories as c on c.hk_product_h = g.nh_link_ga4_event_item_hk_product_h
    where g.nh_link_ga4_event_event_name = 'view_item'
),

order_devices as (
    select link_order_device_hk_order_h as hk_order_h, link_order_device_hk_device_h as hk_device_h
    from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'link_order_device')
),

purchasers as (
    select distinct c.category, d.hk_device_h
    from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'sat_order_line_history') as g
    inner join {{ ref('c2_sat_order_history') }} as o
        on o.hk_order_h = g.hub_order_hk_order_h and o.ledts is null
    inner join order_devices as d on d.hk_order_h = g.hub_order_hk_order_h
    inner join categories as c on c.hk_product_h = g.hub_product_hk_product_h
    where g.sat_order_line_history_ledts is null
      and o.order_status != 'cancelled'
)

select
    v.category,
    count(*) as viewers,
    count(p.hk_device_h) as purchasers,
    round(safe_divide(count(p.hk_device_h), count(*)), 6) as cvr
from viewers as v
left join purchasers as p using (category, hk_device_h)
group by v.category
order by v.category
