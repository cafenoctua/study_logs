{{
  config(
    partition_by={'field': 'event_date', 'data_type': 'date'},
    cluster_by=['event_name', 'user_pseudo_id']
  )
}}

with source as (
    select *
    from {{ source('ga4', 'events') }}
    where _TABLE_SUFFIX between '{{ var("ga4_start_suffix") }}' and '{{ var("ga4_end_suffix") }}'
),

renamed as (
    select
        parse_date('%Y%m%d', event_date) as event_date,
        timestamp_micros(event_timestamp) as event_at,
        event_timestamp,
        event_name,
        event_bundle_sequence_id,
        {{ ga4_clean('user_pseudo_id') }} as user_pseudo_id,
        {{ ga4_event_param('ga_session_id', 'int_value') }} as ga_session_id,
        {{ ga4_event_param('ga_session_number', 'int_value') }} as ga_session_number,
        {{ ga4_event_param('page_location') }} as page_location,
        {{ ga4_clean('ecommerce.transaction_id') }} as transaction_id,
        ecommerce.purchase_revenue_in_usd as purchase_revenue_usd,
        ecommerce.total_item_quantity as total_item_quantity,
        device.category as device_category,
        geo.country as country,
        traffic_source.source as traffic_source,
        traffic_source.medium as traffic_medium,
        traffic_source.name as traffic_campaign,
        array_length(items) as item_count,
        to_json_string(event_params) as event_params_json,
        to_json_string(items) as items_json
    from source
)

select
    -- GA4 にはイベントの ID がないので、同じ値の行を区別する連番も含めてハッシュにする
    to_hex(md5(concat(
        user_pseudo_id, '|', cast(event_timestamp as string), '|', event_name, '|',
        coalesce(cast(event_bundle_sequence_id as string), ''), '|',
        cast(row_number() over (
            partition by user_pseudo_id, event_timestamp, event_name, event_bundle_sequence_id
            order by event_params_json, items_json
        ) as string)
    ))) as event_key,
    event_date,
    event_at,
    event_name,
    user_pseudo_id,
    ga_session_id,
    ga_session_number,
    -- セッションは user_pseudo_id と ga_session_id の組で一意（ga_session_id がないイベントは NULL）
    if(ga_session_id is null, null, concat(user_pseudo_id, '-', cast(ga_session_id as string))) as session_key,
    page_location,
    transaction_id,
    purchase_revenue_usd,
    total_item_quantity,
    device_category,
    country,
    traffic_source,
    traffic_medium,
    traffic_campaign,
    item_count
from renamed
-- 端末の ID が無効なイベントは使わない（scripts/data と同じ条件）
where user_pseudo_id is not null
