select
    session_key,
    user_pseudo_id,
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
    traffic_medium
from {{ ref('stg_ga4_sessions') }}
