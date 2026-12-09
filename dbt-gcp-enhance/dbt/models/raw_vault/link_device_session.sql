{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 端末とセッションの Link（1行 = 1セッションとその端末） -#}
{%- set yaml_metadata -%}
link_hashkey: hk_device_session_l
foreign_hashkeys:
  - hk_device_h
  - hk_session_h
source_models:
  stg_dv_ga4_sessions:
    rsrc_static: 'ga4.events'
{%- endset -%}

{{ datavault4dbt.link(yaml_metadata=yaml_metadata) }}
