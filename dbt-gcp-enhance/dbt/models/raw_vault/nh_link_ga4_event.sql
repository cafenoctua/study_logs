{{ config(
    schema='raw_vault',
    materialized='incremental',
    tags=['raw_vault'],
    partition_by={'field': 'event_date', 'data_type': 'date'},
    cluster_by=['event_name']
) }}

{#-
  GA4 のイベントの non-historized link（1行 = 1イベント）。イベントは起きたら変わらないので、属性を Satellite に分けずに Link に持つ
  - 端末（hub_device）とセッション（hub_session）のキーを持つ
  - 属性は stg_ga4_events の列のうち GA4 にある値だけ。session_key（staging で作るキー）は入れない。event_key は GA4 にイベントの ID がないので持つ
-#}
{%- set yaml_metadata -%}
link_hashkey: hk_ga4_event_nl
foreign_hashkeys:
  - hk_device_h
  - hk_session_h
payload:
  - event_key
  - event_date
  - event_at
  - event_name
  - ga_session_number
  - page_location
  - transaction_id
  - purchase_revenue_usd
  - total_item_quantity
  - device_category
  - country
  - traffic_source
  - traffic_medium
  - traffic_campaign
  - item_count
source_models:
  stg_dv_ga4_events:
    rsrc_static: 'ga4.events'
{%- endset -%}

{{ datavault4dbt.nh_link(yaml_metadata=yaml_metadata) }}
