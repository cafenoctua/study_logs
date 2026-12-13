{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 会員の Satellite（hub_member）。CRM の会員の属性を、内容が変わったときだけ積む -#}
{%- set yaml_metadata -%}
parent_hashkey: hk_member_h
src_hashdiff: hd_member_s
src_payload:
  - email_hash
  - member_rank
  - registered_at
source_model: stg_dv_crm_members
{%- endset -%}

{{ datavault4dbt.sat_v0(yaml_metadata=yaml_metadata) }}
