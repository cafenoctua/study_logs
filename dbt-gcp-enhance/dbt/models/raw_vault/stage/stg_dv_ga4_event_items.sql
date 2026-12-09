{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。GA4 のイベントの items の 1要素（stg_ga4_event_items。すべてのイベント名）に、nh_link_ga4_event_item のキーを付ける
  - ldts: event_at（items を持つイベントの時刻）
  - hk_ga4_event_item_nl: event_key・item_index
  - hk_ga4_event_nl は stg_dv_ga4_events と同じ列。端末・セッションは、items を持つイベント（nh_link_ga4_event）からたどる
  - item_id が無効値（NULL）の要素も残す。そのときの hk_product_h は datavault4dbt の unknown key（0 が 32 個）になり、hub_product にはない
-#}
{%- set yaml_metadata -%}
source_model: stg_ga4_event_items
ldts: 'timestamp(event_at)'
rsrc: '!ga4.events'
enable_ghost_records: false
hashed_columns:
  hk_ga4_event_item_nl:
    - event_key
    - item_index
  hk_ga4_event_nl:
    - event_key
  hk_product_h:
    - item_id
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
