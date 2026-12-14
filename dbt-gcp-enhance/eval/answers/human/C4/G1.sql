-- 出どころ: dbt/analyses/c4/g1_member_rank_net_sales_c4.sql（dbt compile したもの）
-- G1（C4: Graph の Measures）: 会員ランク別の、返品を差し引いた純売上（期間全体）
-- 業務の定義（売上・純売上・人物・ランク・会員でない注文の扱い）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 明細（fct_order_lines）と返品（fct_returns）は別の根なので、2つの GRAPH_EXPAND をランクで JOIN する。どちらも fct_orders → dim_member でランクに届く
-- 会員でない注文はランクが NULL なので、JOIN の前に置き換える（NULL のままだと JOIN で落ちる）
with sales as (
    select
        coalesce(dim_member_member_rank, 'non_member') as member_rank,
        AGG(fct_order_lines_line_amount_not_cancelled) as gross_sales
    from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_order_lines')
    group by member_rank
),

refunds as (
    select
        coalesce(dim_member_member_rank, 'non_member') as member_rank,
        AGG(fct_returns_refund_amount_total) as refund_amount
    from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_returns')
    where not fct_orders_is_cancelled
    group by member_rank
)

select
    member_rank,
    s.gross_sales,
    coalesce(r.refund_amount, 0) as refund_amount,
    s.gross_sales - coalesce(r.refund_amount, 0) as net_sales
from sales as s
left join refunds as r using (member_rank)
order by member_rank