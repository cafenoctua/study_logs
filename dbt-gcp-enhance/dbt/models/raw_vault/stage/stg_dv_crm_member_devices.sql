{{ config(schema='raw_vault', materialized='view', tags=['raw_vault'], static_analysis='off') }}

{#-
  Raw Vault の stage。CRM の会員と端末の紐づけ 1行（stg_crm_member_devices）に、
  hub_member・hub_device・link_member_device・sat_member_device のキーを付ける
  - ldts: linked_at（紐づけが判明した時刻。あとから判明した紐づけは、端末の最後のイベントより後になる）
-#}
{%- set yaml_metadata -%}
source_model: stg_crm_member_devices
ldts: 'timestamp(linked_at)'
rsrc: '!src.crm_member_devices'
enable_ghost_records: false
hashed_columns:
  hk_member_h:
    - member_id
  hk_device_h:
    - user_pseudo_id
  hk_member_device_l:
    - member_id
    - user_pseudo_id
  hd_member_device_s:
    is_hashdiff: true
    columns:
      - linked_at
{%- endset -%}

{{ datavault4dbt.stage(yaml_metadata=yaml_metadata) }}
