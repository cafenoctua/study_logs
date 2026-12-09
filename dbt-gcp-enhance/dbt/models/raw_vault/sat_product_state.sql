{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 商品の状態の Satellite（hub_product）。PIM の pim_products（商品名と、その時点のカテゴリ・定価）を、内容が変わったときだけ積む -#}
{%- set yaml_metadata -%}
parent_hashkey: hk_product_h
src_hashdiff: hd_product_state_s
src_payload:
  - product_name
  - category
  - list_price
  - updated_at
source_model: stg_dv_pim_products
{%- endset -%}

{{ datavault4dbt.sat_v0(yaml_metadata=yaml_metadata) }}
