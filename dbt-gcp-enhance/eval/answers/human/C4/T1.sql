-- 出どころ: dbt/analyses/c4/t1_category_sales_at_order_c4.sql（dbt compile したもの）
-- T1（C4: Graph の Measures）: 2021-01 の売上を、購入した時点のカテゴリで集計
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 購入した時点のカテゴリは fct_order_lines → dim_product_version（注文した時刻に有効だった版）でたどる
select
    dim_product_version_category as category,
    AGG(fct_order_lines_line_amount_not_cancelled) as sales_amount
from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_order_lines')
where fct_order_lines_order_date between date '2021-01-01' and date '2021-01-31'
group by category
order by category