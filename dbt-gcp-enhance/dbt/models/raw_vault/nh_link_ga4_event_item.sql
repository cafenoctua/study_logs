{{ config(
    schema='raw_vault',
    materialized='incremental',
    tags=['raw_vault'],
    cluster_by=['hk_product_h']
) }}

{#-
  GA4 のイベントの items の non-historized link（1行 = 1イベントの items の1要素）
  - items を持つイベント（nh_link_ga4_event）と商品（hub_product）のキーを持つ。端末・セッションはイベントからたどる
  - すべてのイベント名の items を持つ（view_item・add_to_cart・purchase など）。item_id が無効値（NULL）の要素も残す（hk_product_h は unknown key）
  - 属性は GA4 の items の値だけ
-#}
{%- set yaml_metadata -%}
link_hashkey: hk_ga4_event_item_nl
foreign_hashkeys:
  - hk_ga4_event_nl
  - hk_product_h
payload:
  - item_index
  - item_name
  - item_category
  - item_variant
  - price_usd
  - quantity
  - item_revenue_usd
source_models:
  stg_dv_ga4_event_items:
    rsrc_static: 'ga4.events'
{%- endset -%}

{{ datavault4dbt.nh_link(yaml_metadata=yaml_metadata) }}
