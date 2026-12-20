-- X4（C2: Raw Vault の上の Graph、GQL）: 売上が最大の商品から、共購買を2段までたどった到達範囲
-- 1段 = 商品 ← Link（明細）→ 注文 ← Link（明細）→ 商品。2段は同じパターンを2回つなげる
-- 起点の選び方と、段ごとの「まだ出ていない商品」の判定は SQL で行う
with lines as (
    select distinct order_id, line_number, product_id, line_amount
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (l)-[]->(p:hub_product)
        WHERE s.ledts IS NULL AND so.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (o.order_id, l.line_number, p.product_id, s.line_amount)
    )
),

sales as (
    select product_id, sum(line_amount) as sales_amount from lines group by product_id
),

seed as (
    select product_id from sales order by sales_amount desc, product_id limit 1
),

reach as (
    select distinct h1_product_id, h2_product_id
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:hub_product)<-[]-(:link_order_product)-[]->(o1:hub_order)<-[]-(:link_order_product)-[]->(h1:hub_product)
              <-[]-(:link_order_product)-[]->(o2:hub_order)<-[]-(:link_order_product)-[]->(h2:hub_product),
              (o1)<-[]-(so1:sat_order_history),
              (o2)<-[]-(so2:sat_order_history)
        WHERE so1.ledts IS NULL AND so2.ledts IS NULL
          AND so1.order_status != 'cancelled' AND so2.order_status != 'cancelled'
          AND s.product_id = (select product_id from seed)
          AND h1.product_id != s.product_id
        COLUMNS (h1.product_id AS h1_product_id, h2.product_id AS h2_product_id)
    )
),

hop1 as (select distinct h1_product_id as product_id from reach),

hop2 as (
    select distinct h2_product_id as product_id
    from reach
    where h2_product_id not in (select product_id from seed)
      and h2_product_id not in (select product_id from hop1)
),

hops as (
    select 1 as hop, product_id from hop1
    union all
    select 2 as hop, product_id from hop2
)

select
    (select product_id from seed) as seed_product_id,
    h.hop,
    count(*) as products,
    sum(s.sales_amount) as sales_amount
from hops as h
inner join sales as s using (product_id)
group by h.hop
