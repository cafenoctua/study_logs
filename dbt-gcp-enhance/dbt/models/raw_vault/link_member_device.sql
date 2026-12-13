{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#- 会員と端末の Link（1行 = 1会員 × 1端末）。紐づけが判明した時刻（linked_at）は Satellite（sat_member_device）に持つ -#}
{%- set yaml_metadata -%}
link_hashkey: hk_member_device_l
foreign_hashkeys:
  - hk_member_h
  - hk_device_h
source_models:
  stg_dv_crm_member_devices:
    rsrc_static: 'src.crm_member_devices'
{%- endset -%}

{{ datavault4dbt.link(yaml_metadata=yaml_metadata) }}
