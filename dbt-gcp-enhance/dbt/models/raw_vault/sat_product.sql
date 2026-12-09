{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#-
  商品の版の Satellite（hub_product）。PIM の履歴の届いた行を、届いた順（ldts = recorded_at）に積む
  - 1商品に版（valid_from〜valid_to）が複数あり、同じ版にあとから届いた訂正の行もある。どれも消さずに残す
  - staging で足した列（product_version_key・is_current_record など）は入れない。ソースにある列だけを持つ
-#}
{%- set yaml_metadata -%}
parent_hashkey: hk_product_h
src_hashdiff: hd_product_s
src_payload:
  - valid_from
  - valid_to
  - list_price
  - category
source_model: stg_dv_pim_product_history
{%- endset -%}

{{ datavault4dbt.sat_v0(yaml_metadata=yaml_metadata) }}
