-- GA4 のセッション。GA4 のイベント（nh_link_ga4_event）をセッション（hub_session）ごとに集計する
-- session_key は staging と同じ式（user_pseudo_id-ga_session_id）。ga_session_id がないイベントは hub_session に当たらないので入らない
-- 端末の種類・国・流入元は、セッションの最初のイベントの NULL でない値（stg_ga4_sessions と同じ）
with events as (
    select
        concat(s.user_pseudo_id, '-', cast(s.ga_session_id as string)) as session_key,
        s.user_pseudo_id,
        e.ga_session_number,
        e.event_date,
        e.event_at,
        e.event_name,
        e.device_category,
        e.country,
        e.traffic_source,
        e.traffic_medium
    from {{ ref('nh_link_ga4_event') }} as e
    inner join {{ ref('hub_session') }} as s using (hk_session_h)
)

select
    session_key,
    user_pseudo_id,
    max(ga_session_number) as ga_session_number,
    -- 日付は GA4 の event_date（America/Los_Angeles）に合わせる
    min(event_date) as session_date,
    min(event_at) as session_start_at,
    max(event_at) as session_end_at,
    count(*) as event_count,
    countif(event_name = 'page_view') as page_view_count,
    countif(event_name = 'view_item') as view_item_count,
    countif(event_name = 'add_to_cart') as add_to_cart_count,
    countif(event_name = 'purchase') as purchase_event_count,
    countif(event_name = 'purchase') > 0 as has_purchase,
    array_agg(device_category ignore nulls order by event_at limit 1)[safe_offset(0)] as device_category,
    array_agg(country ignore nulls order by event_at limit 1)[safe_offset(0)] as country,
    array_agg(traffic_source ignore nulls order by event_at limit 1)[safe_offset(0)] as traffic_source,
    array_agg(traffic_medium ignore nulls order by event_at limit 1)[safe_offset(0)] as traffic_medium
from events
group by session_key, user_pseudo_id
