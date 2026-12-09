{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。GA4 の transaction_id があるイベント（stg_dv_ga4_purchases_prep）に、hub_order・link_order_session のキーを付ける
  - GA4 の transaction_id を注文のビジネスキー（OMS の order_id と同じ値）としてハッシュする。OMS にない transaction_id もそのまま通す
  - ldts: event_at
  - hk_order_session_l: transaction_id・user_pseudo_id・ga_session_id
-#}
{%- set yaml_metadata -%}
source_model: stg_dv_ga4_purchases_prep
ldts: 'timestamp(event_at)'
rsrc: '!ga4.events'
enable_ghost_records: false
hashed_columns:
  hk_order_h:
    - transaction_id
  hk_session_h:
    - user_pseudo_id
    - ga_session_id
  hk_order_session_l:
    - transaction_id
    - user_pseudo_id
    - ga_session_id
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
