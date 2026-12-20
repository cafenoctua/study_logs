{{
  config(
    partition_by={'field': 'view_date', 'data_type': 'date'},
    cluster_by=['product_id']
  )
}}

-- GA4 の view_item イベントの items を、1行 = 1イベントの1商品にしたもの
select
    event_item_key,
    event_key,
    user_pseudo_id,
    session_key,
    item_id as product_id,
    item_variant,
    event_at as viewed_at,
    event_date as view_date
from {{ ref('stg_ga4_event_items') }}
where event_name = 'view_item'
