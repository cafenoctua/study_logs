-- 出どころ: dbt/analyses/c4/g2_order_averages_c4.sql（dbt compile したもの）
-- G2（C4: Graph の Measures）: 1注文あたりの平均点数と平均注文額
-- 業務の定義は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 注文の粒度（fct_orders）と明細の粒度（fct_order_lines）の Measures を、fan-out させずに同じクエリで集計する
select
    round(AGG(fct_order_lines_quantity_not_cancelled) / AGG(fct_orders_order_count_not_cancelled), 4) as avg_items_per_order,
    round(AGG(fct_order_lines_line_amount_not_cancelled) / AGG(fct_orders_order_count_not_cancelled), 2) as avg_order_value
from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_order_lines')