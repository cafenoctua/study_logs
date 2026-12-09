{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 注文と端末の Link（1行 = 1注文とそれをした端末） -#}
{%- set yaml_metadata -%}
link_hashkey: hk_order_device_l
foreign_hashkeys:
  - hk_order_h
  - hk_device_h
source_models:
  stg_dv_oms_orders:
    rsrc_static: 'src.oms_orders'
{%- endset -%}

{{ datavault4dbt.link(yaml_metadata=yaml_metadata) }}
