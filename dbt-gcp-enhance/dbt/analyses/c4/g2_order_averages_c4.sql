{{ config(static_analysis='off') }}
-- G2（C4: Graph の Measures）: 1注文あたりの平均点数と平均注文額
-- 業務の定義は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 注文の粒度（c4_fct_orders）と明細の粒度（c4_fct_order_lines）の Measures を、fan-out させずに同じクエリで集計する
select
    round(AGG(c4_fct_order_lines_c4_quantity_not_cancelled) / AGG(c4_fct_orders_c4_order_count_not_cancelled), 4) as avg_items_per_order,
    round(AGG(c4_fct_order_lines_c4_line_amount_not_cancelled) / AGG(c4_fct_orders_c4_order_count_not_cancelled), 2) as avg_order_value
from GRAPH_EXPAND({{ graph_name('c4_graph') }}, start_node => 'c4_fct_order_lines')
