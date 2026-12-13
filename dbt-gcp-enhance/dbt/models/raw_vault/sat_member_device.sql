{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 会員と端末の紐づけの Satellite（link_member_device）。紐づけが判明した時刻（CRM の linked_at）を、内容が変わったときだけ積む -#}
{%- set yaml_metadata -%}
parent_hashkey: hk_member_device_l
src_hashdiff: hd_member_device_s
src_payload:
  - linked_at
source_model: stg_dv_crm_member_devices
{%- endset -%}

{{ datavault4dbt.sat_v0(yaml_metadata=yaml_metadata) }}
