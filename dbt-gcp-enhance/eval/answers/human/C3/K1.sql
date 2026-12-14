-- 出どころ: dbt/analyses/c3/k1_daily_category_sales_c3.sql（dbt compile したもの）
-- K1（C3: Graph の Measures）: 2020-12 のカテゴリ別日次売上
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- c3_graph は根が複数（fct_order_lines・fct_returns など）あるので start_node を渡す
select
    fct_order_lines_order_date as order_date,
    dim_product_category as category,
    AGG(fct_order_lines_line_amount_not_cancelled) as sales_amount
from GRAPH_EXPAND('${PROJECT_ID}.c3_mart.c3_graph', start_node => 'fct_order_lines')
where fct_order_lines_order_date between date '2020-12-01' and date '2020-12-31'
group by order_date, category
order by order_date, category