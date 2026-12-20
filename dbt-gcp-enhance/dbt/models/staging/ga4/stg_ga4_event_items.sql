{{
  config(
    partition_by={'field': 'event_date', 'data_type': 'date'},
    cluster_by=['event_name', 'item_id']
  )
}}

-- items を展開した、1行 = 1イベントの1商品
-- stg_ga4_events と同じ event_key を作るため、同じ並びで連番を振ってから展開する
with source as (
    select *
    from {{ source('ga4', 'events') }}
    where _TABLE_SUFFIX between '{{ var("ga4_start_suffix") }}' and '{{ var("ga4_end_suffix") }}'
),

events as (
    select
        parse_date('%Y%m%d', event_date) as event_date,
        timestamp_micros(event_timestamp) as event_at,
        event_timestamp,
        event_name,
        event_bundle_sequence_id,
        {{ ga4_clean('user_pseudo_id') }} as user_pseudo_id,
        {{ ga4_event_param('ga_session_id', 'int_value') }} as ga_session_id,
        {{ ga4_clean('ecommerce.transaction_id') }} as transaction_id,
        to_json_string(event_params) as event_params_json,
        to_json_string(items) as items_json,
        items
    from source
),

keyed as (
    select
        to_hex(md5(concat(
            user_pseudo_id, '|', cast(event_timestamp as string), '|', event_name, '|',
            coalesce(cast(event_bundle_sequence_id as string), ''), '|',
            cast(row_number() over (
                partition by user_pseudo_id, event_timestamp, event_name, event_bundle_sequence_id
                order by event_params_json, items_json
            ) as string)
        ))) as event_key,
        *
    from events
    where user_pseudo_id is not null
)

select
    concat(k.event_key, '-', cast(item_offset as string)) as event_item_key,
    k.event_key,
    item_offset as item_index,
    k.event_date,
    k.event_at,
    k.event_name,
    k.user_pseudo_id,
    if(k.ga_session_id is null, null, concat(k.user_pseudo_id, '-', cast(k.ga_session_id as string))) as session_key,
    k.transaction_id,
    {{ ga4_clean('i.item_id') }} as item_id,
    {{ ga4_clean('i.item_name') }} as item_name,
    {{ ga4_clean('i.item_category') }} as item_category,
    {{ ga4_clean('i.item_variant') }} as item_variant,
    i.price_in_usd as price_usd,
    i.quantity,
    i.item_revenue_in_usd as item_revenue_usd
from keyed as k
cross join unnest(k.items) as i with offset as item_offset
