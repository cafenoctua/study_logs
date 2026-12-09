{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。PIM の商品の履歴（pim_product_history）の届いた行 1行に、hub_product・sat_product のキーを付ける
  - ldts: recorded_at（その行が PIM に届いた時刻）。あとから届いた訂正は、同じ valid_from で後の ldts の行になる
  - 届いた行をすべて通す（staging の is_current_record では絞らない）
  - hashdiff に valid_from・valid_to を入れる。1商品に版が複数あるので、版の期間も比べる対象にする
  - ldts は列名ではなく式（timestamp(...)）で渡す。列名だけを書くと、stage がその元の列を出力から落とす（datavault4dbt の copy_rsrc_ldts_input_columns の既定）
-#}
{%- set yaml_metadata -%}
source_model: stg_pim_product_history
ldts: 'timestamp(recorded_at)'
rsrc: '!src.pim_product_history'
enable_ghost_records: false
hashed_columns:
  hk_product_h:
    - product_id
  hd_product_s:
    is_hashdiff: true
    columns:
      - valid_from
      - valid_to
      - list_price
      - category
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
