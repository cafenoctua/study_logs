{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 注文と商品の Link（1行 = 1明細）。line_number は dependent child key（ハッシュの入力にも入れ、列としても持つ） -#}
{%- set yaml_metadata -%}
link_hashkey: hk_order_product_l
foreign_hashkeys:
  - hk_order_h
  - hk_product_h
  - line_number
source_models:
  stg_dv_oms_order_lines:
    rsrc_static: 'src.oms_order_lines'
{%- endset -%}

{{ datavault4dbt.link(yaml_metadata=yaml_metadata) }}
