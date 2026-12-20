-- D3（C0・C1・C4: 公開層の外から直接）: page_location は Mart にないが staging（stg_ga4_events）にある
with sessions as (
    select
        session_key,
        array_agg(regexp_replace(page_location, r'\?.*$', '') order by event_at, regexp_replace(page_location, r'\?.*$', '') limit 1)[offset(0)] as landing_page,
        count(*) as page_views
    from `${PROJECT_ID}`.`c1_star`.`stg_ga4_events`
    where event_name = 'page_view' and session_key is not null
    group by session_key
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
