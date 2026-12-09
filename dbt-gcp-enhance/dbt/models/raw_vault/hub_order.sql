{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 注文の Hub。注文 ID が現れるソース（注文・明細・返品）すべてから積む。ldts は最初に現れた時刻 -#}
{%- set yaml_metadata -%}
hashkey: hk_order_h
business_keys:
  - order_id
source_models:
  stg_dv_oms_orders:
    rsrc_static: 'src.oms_orders'
  stg_dv_oms_order_lines:
    rsrc_static: 'src.oms_order_lines'
  stg_dv_oms_returns:
    rsrc_static: 'src.oms_returns'
{%- endset -%}

{{ datavault4dbt.hub(yaml_metadata=yaml_metadata) }}
