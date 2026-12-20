-- X2（C4: Graph の Measures）: 会員ランク別の人物数・注文数・売上・返金額・返金率・セッション数・1人あたりセッション数
-- 注文・明細・返品は GRAPH_EXPAND の Measures で、それぞれのキーの粒度で数える（fan-out しない）
-- セッションは人物へのエッジがない（person_key はプロパティ）ので Measures では人物ランクに届かない。テーブルを SQL で JOIN する
with orders as (
    select
        dim_member_member_rank as member_rank,
        AGG(dim_member_person_count) as persons,
        AGG(fct_orders_order_count) as orders
    from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_orders')
    where dim_member_member_rank is not null and not fct_orders_is_cancelled
    group by member_rank
),

sales as (
    select dim_member_member_rank as member_rank, AGG(fct_order_lines_line_amount_not_cancelled) as gross_sales
    from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_order_lines')
    where dim_member_member_rank is not null
    group by member_rank
),

refunds as (
    select dim_member_member_rank as member_rank, AGG(fct_returns_refund_amount_total) as refund_amount
    from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_returns')
    where dim_member_member_rank is not null and not fct_orders_is_cancelled
    group by member_rank
),

sessions as (
    select m.member_rank, count(*) as sessions
    from (
        select distinct person_key
        from `${PROJECT_ID}`.`c4_mart`.`fct_orders`
        where not is_cancelled and person_key is not null
    ) as b
    inner join `${PROJECT_ID}`.`c4_mart`.`dim_member` as m using (person_key)
    inner join `${PROJECT_ID}`.`c4_mart`.`fct_sessions` as s using (person_key)
    group by m.member_rank
)

select
    o.member_rank,
    o.persons,
    o.orders,
    s.gross_sales,
    coalesce(r.refund_amount, 0) as refund_amount,
    round(safe_divide(coalesce(r.refund_amount, 0), s.gross_sales), 4) as refund_rate,
    coalesce(se.sessions, 0) as sessions,
    round(coalesce(se.sessions, 0) / o.persons, 4) as sessions_per_person
from orders as o
inner join sales as s using (member_rank)
left join refunds as r using (member_rank)
left join sessions as se using (member_rank)
