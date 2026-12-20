-- D2（C2: nh_link_ga4_event_item に item_variant を足した後）: items → イベント → 端末をたどる
select
    item_variant,
    count(*) as item_views,
    count(distinct user_pseudo_id) as devices
from GRAPH_TABLE(
    `${PROJECT_ID}`.`c2_graph`.`c2_graph`
    MATCH (i:nh_link_ga4_event_item)-[]->(e:nh_link_ga4_event)-[]->(d:hub_device)
    WHERE e.event_name = 'view_item'
      AND i.item_variant IS NOT NULL AND i.item_variant NOT IN ('', '(not set)')
    COLUMNS (i.hk_ga4_event_item_nl, i.item_variant, d.user_pseudo_id)
)
group by item_variant
