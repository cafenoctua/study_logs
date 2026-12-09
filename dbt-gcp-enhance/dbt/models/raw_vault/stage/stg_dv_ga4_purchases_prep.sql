{{ config(schema='raw_vault', materialized='view', tags=['raw_vault']) }}

-- GA4 のイベントのうち、transaction_id があるもの（stg_dv_ga4_purchases の入力）
-- datavault4dbt の Hub・Link は NULL のビジネスキーを除かないので、前の層で NULL を除く
select
    event_key,
    event_at,
    user_pseudo_id,
    ga_session_id,
    transaction_id
from {{ ref('stg_ga4_events') }}
where transaction_id is not null
