-- D2（C4: Mart に item_variant を足した後）
select
    item_variant,
    count(*) as item_views,
    count(distinct user_pseudo_id) as devices
from `${PROJECT_ID}`.`c4_mart`.`fct_item_views`
where item_variant is not null and item_variant not in ('', '(not set)')
group by item_variant
