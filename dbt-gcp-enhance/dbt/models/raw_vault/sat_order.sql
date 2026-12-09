{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 注文の Satellite（hub_order）。OMS の注文ヘッダの属性を、内容が変わったときだけ積む -#}
{%- set yaml_metadata -%}
parent_hashkey: hk_order_h
src_hashdiff: hd_order_s
src_payload:
  - ordered_at
  - order_date
  - order_status
  - currency
  - merchandise_amount
  - shipping_fee
  - tax_amount
  - total_amount
source_model: stg_dv_oms_orders
{%- endset -%}

{{ datavault4dbt.sat_v0(yaml_metadata=yaml_metadata) }}
