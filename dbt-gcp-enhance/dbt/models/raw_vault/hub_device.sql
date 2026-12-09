{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 端末の Hub。ビジネスキーは user_pseudo_id（OMS の ga_client_id）。今は OMS の注文からだけ積む -#}
{%- set yaml_metadata -%}
hashkey: hk_device_h
business_keys:
  - user_pseudo_id
source_models:
  stg_dv_oms_orders:
    rsrc_static: 'src.oms_orders'
{%- endset -%}

{{ datavault4dbt.hub(yaml_metadata=yaml_metadata) }}
