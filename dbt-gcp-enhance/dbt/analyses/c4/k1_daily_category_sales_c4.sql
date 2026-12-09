{{ config(static_analysis='off') }}
-- K1（C4: Graph の Measures）: 2020-12 のカテゴリ別日次売上
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- c4_graph は根が複数（c4_fct_order_lines・c4_fct_returns など）あるので start_node を渡す
select
    c4_fct_order_lines_order_date as order_date,
    c4_dim_product_category as category,
    AGG(c4_fct_order_lines_c4_line_amount_not_cancelled) as sales_amount
from GRAPH_EXPAND({{ graph_name('c4_graph') }}, start_node => 'c4_fct_order_lines')
where c4_fct_order_lines_order_date between date '2020-12-01' and date '2020-12-31'
group by order_date, category
order by order_date, category
