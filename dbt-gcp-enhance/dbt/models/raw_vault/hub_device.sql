{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 端末の Hub。ビジネスキーは user_pseudo_id（OMS の ga_client_id・GA4 の user_pseudo_id）。OMS の注文と GA4 のイベントから積む。ldts は最初に現れた時刻 -#}
{%- set yaml_metadata -%}
hashkey: hk_device_h
business_keys:
  - user_pseudo_id
source_models:
  stg_dv_oms_orders:
    rsrc_static: 'src.oms_orders'
  stg_dv_ga4_events:
    rsrc_static: 'ga4.events'
{%- endset -%}

{{ datavault4dbt.hub(yaml_metadata=yaml_metadata) }}
