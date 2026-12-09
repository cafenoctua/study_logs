{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。OMS の返品 1行に、hub_order・hub_product・nh_link_return のキーを付ける
  - ldts: returned_at
  - hk_order_product_l は stg_dv_oms_order_lines と同じ列・同じ順（order_id・product_id・line_number）で作り、返品した明細を指す
  - ldts は列名ではなく式（timestamp(...)）で渡す。列名だけを書くと、stage がその元の列を出力から落とす（datavault4dbt の copy_rsrc_ldts_input_columns の既定）
-#}
{%- set yaml_metadata -%}
source_model: stg_oms_returns
ldts: 'timestamp(returned_at)'
rsrc: '!src.oms_returns'
enable_ghost_records: false
hashed_columns:
  hk_return_nl:
    - return_id
  hk_order_h:
    - order_id
  hk_product_h:
    - product_id
  hk_order_product_l:
    - order_id
    - product_id
    - line_number
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
