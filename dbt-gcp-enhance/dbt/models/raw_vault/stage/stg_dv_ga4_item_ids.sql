{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。GA4 のイベントの items のうち item_id がある要素（stg_dv_ga4_item_ids_prep）に、hub_product のキーを付ける
  - ldts: event_at
-#}
{%- set yaml_metadata -%}
source_model: stg_dv_ga4_item_ids_prep
ldts: 'timestamp(event_at)'
rsrc: '!ga4.events'
enable_ghost_records: false
hashed_columns:
  hk_product_h:
    - item_id
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
