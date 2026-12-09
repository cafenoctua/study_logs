-- 1行 = 1カテゴリ × 1端末。カテゴリは dim_product の category（現在の値）
-- GA4 の view_item・purchase の商品と、OMS の注文明細を、カテゴリ × 端末で数える（データの全期間）
with item_views as (
    select
        p.category,
        v.user_pseudo_id,
        count(*) as view_item_count,
        min(v.viewed_at) as first_viewed_at,
        min(v.view_date) as first_viewed_date
    from {{ ref('fct_item_views') }} as v
    inner join {{ ref('dim_product') }} as p using (product_id)
    group by p.category, v.user_pseudo_id
),

ga4_purchase_items as (
    select
        p.category,
        e.user_pseudo_id,
        count(*) as ga4_purchase_item_count
    from {{ ref('stg_ga4_event_items') }} as e
    inner join {{ ref('dim_product') }} as p on p.product_id = e.item_id
    where e.event_name = 'purchase'
    group by p.category, e.user_pseudo_id
),

order_lines as (
    select
        p.category,
        l.user_pseudo_id,
        count(*) as oms_order_line_count,
        countif(not l.is_cancelled) as oms_order_line_count_not_cancelled,
        min(l.ordered_at) as first_ordered_at
    from {{ ref('fct_order_lines') }} as l
    inner join {{ ref('dim_product') }} as p using (product_id)
    group by p.category, l.user_pseudo_id
)

select
    concat(category, '|', user_pseudo_id) as category_device_key,
    category,
    user_pseudo_id,
    coalesce(v.view_item_count, 0) as view_item_count,
    v.first_viewed_at,
    v.first_viewed_date,
    coalesce(g.ga4_purchase_item_count, 0) as ga4_purchase_item_count,
    coalesce(o.oms_order_line_count, 0) as oms_order_line_count,
    coalesce(o.oms_order_line_count_not_cancelled, 0) as oms_order_line_count_not_cancelled,
    o.first_ordered_at
from item_views as v
full outer join ga4_purchase_items as g using (category, user_pseudo_id)
full outer join order_lines as o using (category, user_pseudo_id)
