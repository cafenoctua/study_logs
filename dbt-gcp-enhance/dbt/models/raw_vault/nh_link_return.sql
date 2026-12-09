{{ config(schema='raw_vault', materialized='incremental', tags=['raw_vault']) }}

{#-
  返品の non-historized link（1行 = 1返品）。返品は起きたら変わらない出来事なので、属性を Satellite に分けずに Link に持つ
  - 注文・商品の Hub と、返品した明細（link_order_product）のキーを持つ
  - staging で足した列（order_line_id・return_date）は入れない。ソースにある列だけを持つ
-#}
{%- set yaml_metadata -%}
link_hashkey: hk_return_nl
foreign_hashkeys:
  - hk_order_h
  - hk_product_h
  - hk_order_product_l
payload:
  - return_id
  - line_number
  - return_quantity
  - refund_amount
  - returned_at
source_models:
  stg_dv_oms_returns:
    rsrc_static: 'src.oms_returns'
{%- endset -%}

{{ datavault4dbt.nh_link(yaml_metadata=yaml_metadata) }}
