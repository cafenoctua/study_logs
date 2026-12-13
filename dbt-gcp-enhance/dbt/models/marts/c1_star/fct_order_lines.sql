with lines as (
    select * from {{ ref('stg_oms_order_lines') }}
),

orders as (
    select * from {{ ref('stg_oms_orders') }}
),

-- 注文した端末の人物は fct_orders から引く
order_persons as (
    select order_id, person_key from {{ ref('fct_orders') }}
),

-- 商品の版（dim_product_scd2 の dbt_valid_to IS NULL の行）。版の有効期間は重ならない
product_versions as (
    select product_version_key, product_id, valid_from, valid_to
    from {{ ref('dim_product_version') }}
)

select
    l.order_line_id,
    l.order_id,
    l.line_number,
    l.product_id,
    v.product_version_key,
    o.user_pseudo_id,
    op.person_key,
    o.ordered_at,
    o.order_date,
    o.is_cancelled,
    l.quantity,
    l.unit_price,
    l.line_amount
from lines as l
inner join orders as o using (order_id)
left join order_persons as op using (order_id)
left join product_versions as v
    on v.product_id = l.product_id
    and v.valid_from <= o.ordered_at
    and (v.valid_to is null or o.ordered_at < v.valid_to)
