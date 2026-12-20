{{ config(schema='c2_graph', materialized='view', tags=['c2_graph', 'public']) }}

-- GA4 のセッション（raw_vault.hub_session）の属性の view。1行 = 1セッション
-- raw_vault.nh_link_ga4_event（1行 = 1イベント）を hk_session_h ごとに集計する
-- device_category・country・traffic_source・traffic_medium は、event_at の順で最初の NULL でない値
select
    hk_session_h,
    max(ga_session_number) as ga_session_number,
    min(event_date) as session_date,
    min(event_at) as session_start_at,
    max(event_at) as session_end_at,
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
from {{ ref('nh_link_ga4_event') }}
group by hk_session_h
