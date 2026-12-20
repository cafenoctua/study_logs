-- D2（全構成で同じ。公開層の外から直接）: item_variant は Mart にも staging にも Vault にもないので、GA4 の生データだけで解く
select
    i.item_variant,
    count(*) as item_views,
    count(distinct user_pseudo_id) as devices
from `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`, unnest(items) as i
where _table_suffix between '20201101' and '20210131'
  and event_name = 'view_item'
  and user_pseudo_id is not null
  and user_pseudo_id not in ('', '<Other>', '(not set)')
  and i.item_variant is not null
  and i.item_variant not in ('', '(not set)')
group by i.item_variant
