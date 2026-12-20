-- X2（C0: スター + 素の SQL）: 会員ランク別の人物数・注文数・売上・返金額・返金率・セッション数・1人あたりセッション数
-- 注文・明細・返品・セッションは粒度が違うので、それぞれ人物ランク別に集計してから並べる（1回の JOIN で数えると fan-out する）
with buyers as (
    select distinct o.person_key, m.member_rank
    from `${PROJECT_ID}`.`c1_star`.`fct_orders` as o
    inner join `${PROJECT_ID}`.`c1_star`.`dim_member` as m using (person_key)
    where not o.is_cancelled
),

sales as (
    select b.member_rank,
           count(distinct b.person_key) as persons,
           count(distinct o.order_id) as orders,
           sum(l.line_amount) as gross_sales
    from buyers as b
    inner join `${PROJECT_ID}`.`c1_star`.`fct_orders` as o on o.person_key = b.person_key and not o.is_cancelled
    inner join `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l on l.order_id = o.order_id
    group by b.member_rank
),

refunds as (
    select b.member_rank, sum(r.refund_amount) as refund_amount
    from buyers as b
    inner join `${PROJECT_ID}`.`c1_star`.`fct_orders` as o on o.person_key = b.person_key and not o.is_cancelled
    inner join `${PROJECT_ID}`.`c1_star`.`fct_returns` as r on r.order_id = o.order_id
    group by b.member_rank
),

sessions as (
    select b.member_rank, count(*) as sessions
    from buyers as b
    inner join `${PROJECT_ID}`.`c1_star`.`fct_sessions` as s on s.person_key = b.person_key
    group by b.member_rank
)

select
    s.member_rank,
    s.persons,
    s.orders,
    s.gross_sales,
    coalesce(r.refund_amount, 0) as refund_amount,
    round(safe_divide(coalesce(r.refund_amount, 0), s.gross_sales), 4) as refund_rate,
    coalesce(se.sessions, 0) as sessions,
    round(coalesce(se.sessions, 0) / s.persons, 4) as sessions_per_person
from sales as s
left join refunds as r using (member_rank)
left join sessions as se using (member_rank)
