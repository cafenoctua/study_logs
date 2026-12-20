-- D3（C0・C1・C4: Mart に landing_page を足した後）
with agg as (
    select landing_page, count(*) as sessions, round(avg(page_view_count), 4) as page_views_per_session
    from `${PROJECT_ID}`.`c1_star`.`fct_sessions`
    where landing_page is not null
    group by landing_page
)

select row_number() over (order by sessions desc, landing_page) as rank_no, *
from agg
qualify rank_no <= 10
