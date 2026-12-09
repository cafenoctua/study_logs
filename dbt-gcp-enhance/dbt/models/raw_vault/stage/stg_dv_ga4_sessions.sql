{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。GA4 のセッション 1行（stg_ga4_sessions。ga_session_id があるイベントの user_pseudo_id × ga_session_id）に、
  hub_session・hub_device・link_device_session のキーを付ける
  - 使うのはキー（user_pseudo_id・ga_session_id）と ldts だけ。staging で集計した列（イベント数・最初のイベントの端末など）は Vault に入れない
  - ldts: session_start_at（そのセッションの最初のイベントの時刻）
  - セッションのビジネスキーに端末が含まれるので、hk_device_session_l の入力は hk_session_h と同じ列になる
-#}
{%- set yaml_metadata -%}
source_model: stg_ga4_sessions
ldts: 'timestamp(session_start_at)'
rsrc: '!ga4.events'
enable_ghost_records: false
hashed_columns:
  hk_session_h:
    - user_pseudo_id
    - ga_session_id
  hk_device_h:
    - user_pseudo_id
  hk_device_session_l:
    - user_pseudo_id
    - ga_session_id
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
