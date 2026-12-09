{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#-
  GA4 のセッションの Hub。ビジネスキーは user_pseudo_id × ga_session_id（GA4 の ga_session_id は端末の中でだけ一意）
  - ga_session_id があるイベントの組を1回ずつ持つ（stg_ga4_sessions のキー）。ldts は最初のイベントの時刻
-#}
{%- set yaml_metadata -%}
hashkey: hk_session_h
business_keys:
  - user_pseudo_id
  - ga_session_id
source_models:
  stg_dv_ga4_sessions:
    rsrc_static: 'ga4.events'
{%- endset -%}

{{ datavault4dbt.hub(yaml_metadata=yaml_metadata) }}
