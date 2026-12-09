{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 明細の Satellite（link_order_product）。OMS の注文明細の数量・金額を、内容が変わったときだけ積む -#}
{%- set yaml_metadata -%}
parent_hashkey: hk_order_product_l
src_hashdiff: hd_order_line_s
src_payload:
  - quantity
  - unit_price
  - line_amount
source_model: stg_dv_oms_order_lines
{%- endset -%}

{{ datavault4dbt.sat_v0(yaml_metadata=yaml_metadata) }}
