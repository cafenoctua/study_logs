-- 端末の人物: 端末に紐づくすべての会員 ID（stg_crm_member_devices）の代表（fct_orders・dim_member と同じ組み方）。linked_at では絞らない
-- 1端末が複数の人物に紐づいたときは代表の会員 ID の小さいほう（このデータでは 0 件）
with member_persons as (
    select
        member_id,
        first_value(member_id) over (
            partition by coalesce(email_hash, concat('member_id:', member_id))
            order by registered_at, member_id
        ) as person_key
    from {{ ref('stg_crm_members') }}
),

device_persons as (
    select d.user_pseudo_id, min(p.person_key) as person_key
    from {{ ref('stg_crm_member_devices') }} as d
    inner join member_persons as p using (member_id)
    group by d.user_pseudo_id
)

select
    session_key,
    user_pseudo_id,
    person_key,
    ga_session_number,
    session_date,
    session_start_at,
    session_end_at,
    event_count,
    page_view_count,
    view_item_count,
    add_to_cart_count,
    purchase_event_count,
    purchase_event_count > 0 as has_purchase,
    device_category,
    country,
    traffic_source,
    traffic_medium,
    traffic_campaign,
    landing_page
from {{ ref('stg_ga4_sessions') }}
left join device_persons using (user_pseudo_id)
