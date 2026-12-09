{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。OMS の注文明細 1行に、hub_order・hub_product・link_order_product・sat_order_line のキーを付ける
  - ldts: 注文の ordered_at（stg_dv_oms_order_lines_prep で付けた。stage マクロの prejoin は ldts より後に効くので、前の層で付ける）
  - link_order_product のキーは order_id・product_id・line_number（line_number は dependent child key）。
    stg_dv_oms_returns の hk_order_product_l と同じ列・同じ順で作る
  - ldts は列名ではなく式（timestamp(...)）で渡す。列名だけを書くと、stage がその元の列を出力から落とす（datavault4dbt の copy_rsrc_ldts_input_columns の既定）
-#}
{%- set yaml_metadata -%}
source_model: stg_dv_oms_order_lines_prep
ldts: 'timestamp(ordered_at)'
rsrc: '!src.oms_order_lines'
enable_ghost_records: false
hashed_columns:
  hk_order_h:
    - order_id
  hk_product_h:
    - product_id
  hk_order_product_l:
    - order_id
    - product_id
    - line_number
  hd_order_line_s:
    is_hashdiff: true
    columns:
      - quantity
      - unit_price
      - line_amount
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
