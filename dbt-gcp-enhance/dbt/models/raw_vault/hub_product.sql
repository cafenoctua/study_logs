{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 商品の Hub。商品 ID が現れるソース（PIM の商品・履歴、OMS の明細・返品）すべてから積む。ldts は最初に現れた時刻 -#}
{%- set yaml_metadata -%}
hashkey: hk_product_h
business_keys:
  - product_id
source_models:
  stg_dv_pim_products:
    rsrc_static: 'src.pim_products'
  stg_dv_pim_product_history:
    rsrc_static: 'src.pim_product_history'
  stg_dv_oms_order_lines:
    rsrc_static: 'src.oms_order_lines'
  stg_dv_oms_returns:
    rsrc_static: 'src.oms_returns'
{%- endset -%}

{{ datavault4dbt.hub(yaml_metadata=yaml_metadata) }}
