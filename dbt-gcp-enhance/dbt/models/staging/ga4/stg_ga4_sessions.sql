-- 1行 = 1セッション（user_pseudo_id × ga_session_id）
-- 端末・流入元はセッションの最初のイベントの値を使う
with events as (
    select *
    from {{ ref('stg_ga4_events') }}
    where session_key is not null
)

select
    session_key,
    user_pseudo_id,
    any_value(ga_session_id) as ga_session_id,
    max(ga_session_number) as ga_session_number,
    min(event_at) as session_start_at,
    max(event_at) as session_end_at,
    -- 日付は GA4 の event_date（America/Los_Angeles）に合わせる
    min(event_date) as session_date,
    count(*) as event_count,
    countif(event_name = 'page_view') as page_view_count,
    countif(event_name = 'view_item') as view_item_count,
    countif(event_name = 'add_to_cart') as add_to_cart_count,
    countif(event_name = 'purchase') as purchase_event_count,
    array_agg(device_category ignore nulls order by event_at limit 1)[safe_offset(0)] as device_category,
    array_agg(country ignore nulls order by event_at limit 1)[safe_offset(0)] as country,
    array_agg(traffic_source ignore nulls order by event_at limit 1)[safe_offset(0)] as traffic_source,
    array_agg(traffic_medium ignore nulls order by event_at limit 1)[safe_offset(0)] as traffic_medium,
    array_agg(traffic_campaign ignore nulls order by event_at limit 1)[safe_offset(0)] as traffic_campaign,
    -- ランディングページ: 最初の page_view の page_location（? 以降を除く）
    array_agg(
        if(event_name = 'page_view', regexp_replace(page_location, r'\?.*$', ''), null) ignore nulls
        order by event_at, regexp_replace(page_location, r'\?.*$', '') limit 1
    )[safe_offset(0)] as landing_page
from events
group by session_key, user_pseudo_id
