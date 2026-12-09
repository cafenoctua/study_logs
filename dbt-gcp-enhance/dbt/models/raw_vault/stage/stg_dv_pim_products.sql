{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。PIM の商品の現在の状態（pim_products）1行に、hub_product・sat_product_state のキーを付ける
  - ldts: updated_at
  - ldts は列名ではなく式（timestamp(...)）で渡す。列名だけを書くと、stage がその元の列を出力から落とす（datavault4dbt の copy_rsrc_ldts_input_columns の既定）
-#}
{%- set yaml_metadata -%}
source_model: stg_pim_products
ldts: 'timestamp(updated_at)'
rsrc: '!src.pim_products'
enable_ghost_records: false
hashed_columns:
  hk_product_h:
    - product_id
  hd_product_state_s:
    is_hashdiff: true
    columns:
      - product_name
      - category
      - list_price
      - updated_at
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
