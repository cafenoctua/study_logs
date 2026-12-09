{{ config(schema='raw_vault', materialized='view', tags=['raw_vault']) }}

-- GA4 のイベントの items のうち、item_id がある要素（hub_product に GA4 の商品 ID を積むための stg_dv_ga4_item_ids の入力）
-- datavault4dbt の Hub は NULL のビジネスキーを除かないので、前の層で NULL を除く
select
    item_id,
    event_at
from {{ ref('stg_ga4_event_items') }}
where item_id is not null
