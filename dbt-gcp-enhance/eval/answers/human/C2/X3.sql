-- X3（C2: Raw Vault の上の Graph、GQL）: 同じ注文で一緒に買われた商品ペアのトップ5と、どちらかを返品した注文の割合
-- 商品 ← Link（明細）→ 注文 ← Link（明細）→ 商品 を1つの MATCH で書く。返品は Link への非 Hub Link なので、明細から直接たどれる
with pair_orders as (
    select
        product_a,
        product_b,
        order_id,
        logical_or(returned) as returned
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (sa:sat_order_line_history)-[]->(la:link_order_product)-[]->(a:hub_product),
              (la)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (sb:sat_order_line_history)-[]->(lb:link_order_product)-[]->(b:hub_product),
              (lb)-[]->(o)
        WHERE sa.ledts IS NULL AND sb.ledts IS NULL AND so.ledts IS NULL
          AND so.order_status != 'cancelled'
          AND a.product_id < b.product_id
        COLUMNS (
            a.product_id AS product_a,
            b.product_id AS product_b,
            o.order_id,
            EXISTS { MATCH (:nh_link_return)-[]->(x:link_order_product) WHERE x = la }
              OR EXISTS { MATCH (:nh_link_return)-[]->(y:link_order_product) WHERE y = lb } AS returned
        )
    )
    group by product_a, product_b, order_id
),

pairs as (
    select
        product_a,
        product_b,
        count(*) as orders,
        round(countif(returned) / count(*), 4) as return_order_rate
    from pair_orders
    group by product_a, product_b
)

select
    row_number() over (order by orders desc, product_a, product_b) as rank_no,
    product_a,
    product_b,
    orders,
    return_order_rate
from pairs
qualify rank_no <= 5
