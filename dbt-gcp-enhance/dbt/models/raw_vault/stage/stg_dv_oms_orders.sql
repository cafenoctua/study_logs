{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage（datavault4dbt.stage）。OMS の注文ヘッダ 1行に、hub_order・hub_device・link_order_device・sat_order のキーを付ける
  - ldts: ordered_at（ダミーは一度に投入するので、取り込みの時刻の代わりに、ソースで行ができた時刻を使う）
  - Fusion の静的解析は BigQuery の stage マクロの SQL を解析できないので、モデル単位でオフにする（マクロも自動でオフにする）
  - ldts は列名ではなく式（timestamp(...)）で渡す。列名だけを書くと、stage がその元の列を出力から落とす（datavault4dbt の copy_rsrc_ldts_input_columns の既定）
-#}
{%- set yaml_metadata -%}
source_model: stg_oms_orders
ldts: 'timestamp(ordered_at)'
rsrc: '!src.oms_orders'
enable_ghost_records: false
hashed_columns:
  hk_order_h:
    - order_id
  hk_device_h:
    - user_pseudo_id
  hk_order_device_l:
    - order_id
    - user_pseudo_id
  hd_order_s:
    is_hashdiff: true
    columns:
      - ordered_at
      - order_date
      - order_status
      - currency
      - merchandise_amount
      - shipping_fee
      - tax_amount
      - total_amount
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
