{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#-
  注文とセッションの Link（1行 = GA4 で transaction_id が現れた注文 × セッションの組）
  - GA4 の transaction_id があるイベントから積む。同じ組のイベントが複数あっても1行。ldts はその組の最初のイベントの時刻
  - OMS にない transaction_id の組も残す
-#}
{%- set yaml_metadata -%}
link_hashkey: hk_order_session_l
foreign_hashkeys:
  - hk_order_h
  - hk_session_h
source_models:
  stg_dv_ga4_purchases:
    rsrc_static: 'ga4.events'
{%- endset -%}

{{ datavault4dbt.link(yaml_metadata=yaml_metadata) }}
