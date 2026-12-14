-- 出どころ: dbt/analyses/c0/g1_member_rank_net_sales.sql（dbt compile したもの）
-- G1（C0: 素の SQL）: 会員ランク別の、返品を差し引いた純売上（期間全体）
-- 業務の定義（売上・純売上・人物・ランク・会員でない注文の扱い）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 注文の人物（fct_orders.person_key）から dim_member のランクを引く。明細と返品は粒度が違うので、ランクごとに集計してから JOIN する
-- 会員でない注文はランクが NULL なので、JOIN の前に置き換える（NULL のままだと JOIN で落ちる）
with order_ranks as (
    select
        o.order_id,
        o.is_cancelled,
        coalesce(m.member_rank, 'non_member') as member_rank
    from `${PROJECT_ID}`.`c1_star`.`fct_orders` as o
    left join `${PROJECT_ID}`.`c1_star`.`dim_member` as m using (person_key)
),

sales as (
    select r.member_rank, sum(l.line_amount) as gross_sales
    from `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l
    inner join order_ranks as r using (order_id)
    where not r.is_cancelled
    group by r.member_rank
),

refunds as (
    select r.member_rank, sum(rt.refund_amount) as refund_amount
    from `${PROJECT_ID}`.`c1_star`.`fct_returns` as rt
    inner join order_ranks as r using (order_id)
    where not r.is_cancelled
    group by r.member_rank
)

select
    member_rank,
    s.gross_sales,
    coalesce(r.refund_amount, 0) as refund_amount,
    s.gross_sales - coalesce(r.refund_amount, 0) as net_sales
from sales as s
left join refunds as r using (member_rank)
order by member_rank