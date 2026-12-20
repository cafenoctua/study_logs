-- D3（C2: 公開層の外から直接）: page_location は Raw Vault の GA4 イベント（nh_link_ga4_event）にある
with sessions as (
    select
        hk_session_h,
        array_agg(regexp_replace(page_location, r'\?.*$', '') order by event_at, regexp_replace(page_location, r'\?.*$', '') limit 1)[offset(0)] as landing_page,
        count(*) as page_views
    from `${PROJECT_ID}`.`raw_vault`.`nh_link_ga4_event`
    where event_name = 'page_view' and hk_session_h is not null
    group by hk_session_h
),

agg as (
    select landing_page, count(*) as sessions, round(avg(page_views), 4) as page_views_per_session
    from sessions
    where landing_page is not null
    group by landing_page
)

select row_number() over (order by sessions desc, landing_page) as rank_no, *
from agg
qualify rank_no <= 10
