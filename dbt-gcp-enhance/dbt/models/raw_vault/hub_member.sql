{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 会員の Hub。ビジネスキーは member_id（CRM の会員 ID）。CRM の会員と、会員と端末の紐づけから積む。ldts は最初に現れた時刻 -#}
{%- set yaml_metadata -%}
hashkey: hk_member_h
business_keys:
  - member_id
source_models:
  stg_dv_crm_members:
    rsrc_static: 'src.crm_members'
  stg_dv_crm_member_devices:
    rsrc_static: 'src.crm_member_devices'
{%- endset -%}

{{ datavault4dbt.hub(yaml_metadata=yaml_metadata) }}
