-- 出どころ: dbt/analyses/c4/t2_quantity_around_price_change_c4.sql（dbt compile したもの）
-- T2（C4: Graph の Measures + SQL）: 定価の改定の前後で、同じ商品の販売数量はどう変わったか（改定がある商品ごと）
-- 業務の定義（販売数量の計算・除外する注文・前後の期間）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- Measures で出せるのは版ごとの数量まで。版ごとの結果を、GRAPH_EXPAND の外の SQL で足し合わせる
--   start_node => 'dim_product_version' は全版（明細のない版も）を返す
--   明細は注文した時刻に有効だった版（fct_order_lines → dim_product_version）につながる
with price_changes as (
    select
        dim_product_version_product_id as product_id,
        dim_product_version_valid_from as price_changed_at,
        date(dim_product_version_valid_from, 'America/Los_Angeles') as price_changed_on,
        dim_product_version_previous_list_price as price_before,
        dim_product_version_list_price as price_after
    from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'dim_product_version')
    where dim_product_version_previous_list_price is not null
      and dim_product_version_list_price != dim_product_version_previous_list_price
),

version_quantities as (
    select
        dim_product_version_product_id as product_id,
        dim_product_version_valid_from as version_valid_from,
        AGG(fct_order_lines_quantity_not_cancelled) as quantity
    from GRAPH_EXPAND('${PROJECT_ID}.c4_mart.c4_graph', start_node => 'fct_order_lines')
    group by product_id, version_valid_from
)

select
    c.product_id,
    c.price_changed_on,
    c.price_before,
    c.price_after,
    coalesce(sum(if(q.version_valid_from < c.price_changed_at, q.quantity, 0)), 0) as quantity_before,
    coalesce(sum(if(q.version_valid_from >= c.price_changed_at, q.quantity, 0)), 0) as quantity_after
from price_changes as c
left join version_quantities as q using (product_id)
group by c.product_id, c.price_changed_on, c.price_before, c.price_after
order by c.product_id