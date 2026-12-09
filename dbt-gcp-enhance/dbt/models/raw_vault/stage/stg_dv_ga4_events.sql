{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。GA4 のイベント 1行（stg_ga4_events。端末の ID が無効なイベントは staging で除いてある）に、
  hub_device・nh_link_ga4_event のキーを付ける
  - ldts: event_at（GA4 でイベントが起きた時刻）
  - hk_ga4_event_nl: event_key（GA4 にイベントの ID がないので staging で作ったキー）
  - hk_session_h: user_pseudo_id・ga_session_id。hub_session（stg_dv_ga4_sessions）と同じ列・同じ順
  - rsrc は GA4 の source（ga4.events）
-#}
{%- set yaml_metadata -%}
source_model: stg_ga4_events
ldts: 'timestamp(event_at)'
rsrc: '!ga4.events'
enable_ghost_records: false
hashed_columns:
  hk_ga4_event_nl:
    - event_key
  hk_device_h:
    - user_pseudo_id
  hk_session_h:
    - user_pseudo_id
    - ga_session_id
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
