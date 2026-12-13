{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。CRM の会員 1行（stg_crm_members）に、hub_member・sat_member のキーを付ける
  - ldts: registered_at（ダミーは一度に投入するので、取り込みの時刻の代わりに、ソースで行ができた時刻を使う）
-#}
{%- set yaml_metadata -%}
source_model: stg_crm_members
ldts: 'timestamp(registered_at)'
rsrc: '!src.crm_members'
enable_ghost_records: false
hashed_columns:
  hk_member_h:
    - member_id
  hd_member_s:
    is_hashdiff: true
    columns:
      - email_hash
      - member_rank
      - registered_at
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
