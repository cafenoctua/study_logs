-- X3（C4: スターの Graph、GQL）: 同じ注文で一緒に買われた商品ペアのトップ5と、どちらかを返品した注文の割合
-- 商品 ← 明細 → 注文 ← 明細 → 商品 を1つの MATCH で書く。返品は明細へのエッジがない（order_line_id はプロパティ）ので、
-- 返品のあった注文 × 商品を別の MATCH で取り、SQL で付ける
with pair_orders as (
    select distinct product_a, product_b, order_id
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c4_mart`.`c4_graph`
        MATCH (a:dim_product)<-[]-(la:fct_order_lines)-[]->(o:fct_orders)<-[]-(lb:fct_order_lines)-[]->(b:dim_product)
        WHERE NOT o.is_cancelled AND a.product_id < b.product_id
        COLUMNS (a.product_id AS product_a, b.product_id AS product_b, o.order_id)
    )
),

returned as (
    select distinct order_id, product_id
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c4_mart`.`c4_graph`
        MATCH (o:fct_orders)<-[]-(r:fct_returns)-[]->(p:dim_product)
        COLUMNS (o.order_id, p.product_id)
    )
),

pairs as (
    select
        po.product_a,
        po.product_b,
        count(*) as orders,
        round(countif(ra.order_id is not null or rb.order_id is not null) / count(*), 4) as return_order_rate
    from pair_orders as po
    left join returned as ra on ra.order_id = po.order_id and ra.product_id = po.product_a
    left join returned as rb on rb.order_id = po.order_id and rb.product_id = po.product_b
    group by po.product_a, po.product_b
)

select
    row_number() over (order by orders desc, product_a, product_b) as rank_no,
    product_a,
    product_b,
    orders,
    return_order_rate
from pairs
qualify rank_no <= 5
