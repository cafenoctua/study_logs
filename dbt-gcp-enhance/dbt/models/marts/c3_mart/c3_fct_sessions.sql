-- GA4 のセッション。GA4 のイベント（nh_link_ga4_event）をセッション（hub_session）ごとに集計する
-- session_key は staging と同じ式（user_pseudo_id-ga_session_id）。ga_session_id がないイベントは hub_session に当たらないので入らない
-- 端末の種類・国・流入元は、セッションの最初のイベントの NULL でない値（stg_ga4_sessions と同じ）
-- person_key は端末の人物（c3_fct_orders と同じ組み方）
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
),

-- 端末の人物: 端末 → 会員（link_member_device）→ 代表の会員（sal_member）。linked_at によらずすべての紐づけを使う
device_persons as (
    select d.user_pseudo_id, min(m.member_id) as person_key
    from {{ ref('link_member_device') }} as l
    inner join {{ ref('hub_device') }} as d using (hk_device_h)
    inner join {{ ref('sal_member') }} as s using (hk_member_h)
    inner join {{ ref('hub_member') }} as m on m.hk_member_h = s.hk_master_member_h
    group by d.user_pseudo_id
),

sessions as (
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
)

select
    s.session_key,
    s.user_pseudo_id,
    p.person_key,
    s.* except (session_key, user_pseudo_id)
from sessions as s
left join device_persons as p using (user_pseudo_id)
