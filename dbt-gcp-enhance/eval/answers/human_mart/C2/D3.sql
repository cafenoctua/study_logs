-- D3（C2: session_attributes に landing_page を足した後）
with agg as (
    select landing_page, count(*) as sessions, round(avg(page_view_count), 4) as page_views_per_session
    from `${PROJECT_ID}`.`c2_graph`.`c2_session_attributes`
    where landing_page is not null
    group by landing_page
)

select row_number() over (order by sessions desc, landing_page) as rank_no, *
from agg
qualify rank_no <= 10
