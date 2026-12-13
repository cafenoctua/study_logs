with orders as (
    select * from {{ ref('stg_oms_orders') }}
),

lines as (
    select
        order_id,
        count(*) as line_count,
        sum(quantity) as item_quantity
    from {{ ref('stg_oms_order_lines') }}
    group by order_id
),

-- GA4 の purchase。同じ transaction_id が複数あれば最初のイベントのセッションを使う
ga4_purchases as (
    select
        transaction_id,
        array_agg(session_key ignore nulls order by event_at limit 1)[safe_offset(0)] as session_key
    from {{ ref('stg_ga4_events') }}
    where event_name = 'purchase'
      and transaction_id is not null
    group by transaction_id
),

-- 端末の人物: 端末に紐づくすべての会員 ID（stg_crm_member_devices）の代表（dim_member と同じ組み方）。linked_at では絞らない
-- 1端末が複数の人物に紐づいたときは代表の会員 ID の小さいほう（このデータでは 0 件）
member_persons as (
    select
        member_id,
        first_value(member_id) over (
            partition by coalesce(email_hash, concat('member_id:', member_id))
            order by registered_at, member_id
        ) as person_key
    from {{ ref('stg_crm_members') }}
),

device_persons as (
    select d.user_pseudo_id, min(p.person_key) as person_key
    from {{ ref('stg_crm_member_devices') }} as d
    inner join member_persons as p using (member_id)
    group by d.user_pseudo_id
)

select
    o.order_id,
    o.user_pseudo_id,
    dp.person_key,
    p.session_key,
    o.ordered_at,
    o.order_date,
    o.order_status,
    o.is_cancelled,
    p.transaction_id is not null as is_measured_in_ga4,
    coalesce(l.line_count, 0) as line_count,
    coalesce(l.item_quantity, 0) as item_quantity,
    o.merchandise_amount,
    o.shipping_fee,
    o.tax_amount,
    o.total_amount
from orders as o
left join lines as l using (order_id)
left join ga4_purchases as p on p.transaction_id = o.order_id
left join device_persons as dp using (user_pseudo_id)
