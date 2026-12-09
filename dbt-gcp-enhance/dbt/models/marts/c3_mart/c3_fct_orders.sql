-- 注文。OMS の注文（sat_order の注文ごとに ldts が最大の行）に、端末（link_order_device）、明細の数、
-- GA4 で transaction_id が現れたセッション（link_order_session）を付ける
with orders as (
    select h.order_id, s.*
    from {{ ref('sat_order') }} as s
    inner join {{ ref('hub_order') }} as h using (hk_order_h)
    qualify row_number() over (partition by s.hk_order_h order by s.ldts desc) = 1
),

devices as (
    select l.hk_order_h, d.user_pseudo_id
    from {{ ref('link_order_device') }} as l
    inner join {{ ref('hub_device') }} as d using (hk_device_h)
),

lines as (
    select l.hk_order_h, s.quantity
    from {{ ref('link_order_product') }} as l
    inner join {{ ref('sat_order_line') }} as s using (hk_order_product_l)
    qualify row_number() over (partition by s.hk_order_product_l order by s.ldts desc) = 1
),

lines_agg as (
    select hk_order_h, count(*) as line_count, sum(quantity) as item_quantity
    from lines
    group by hk_order_h
),

-- 同じ注文に組が複数あれば、ldts（その組で transaction_id が最初に現れたイベントの時刻）が最も早い組のセッション
-- session_key は staging と同じ式（user_pseudo_id-ga_session_id）
ga4_sessions as (
    select
        l.hk_order_h,
        concat(s.user_pseudo_id, '-', cast(s.ga_session_id as string)) as session_key
    from {{ ref('link_order_session') }} as l
    inner join {{ ref('hub_session') }} as s using (hk_session_h)
    qualify row_number() over (partition by l.hk_order_h order by l.ldts) = 1
)

select
    o.order_id,
    d.user_pseudo_id,
    g.session_key,
    o.ordered_at,
    o.order_date,
    o.order_status,
    o.order_status = 'cancelled' as is_cancelled,
    g.hk_order_h is not null as is_measured_in_ga4,
    coalesce(l.line_count, 0) as line_count,
    coalesce(l.item_quantity, 0) as item_quantity,
    o.merchandise_amount,
    o.shipping_fee,
    o.tax_amount,
    o.total_amount
from orders as o
left join devices as d using (hk_order_h)
left join lines_agg as l using (hk_order_h)
left join ga4_sessions as g using (hk_order_h)
