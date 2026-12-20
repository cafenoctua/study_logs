-- X4（C4: スターの Graph、GQL）: 売上が最大の商品から、共購買を2段までたどった到達範囲
-- 「商品 ← 明細 → 注文 ← 明細 → 商品」を1段とし、2段は同じパターンを2回つなげた MATCH で書く
-- 起点の選び方と、段ごとの「まだ出ていない商品」の判定は SQL で行う（GQL の量化パスでは段ごとの除外を書けない）
with sales as (
    select product_id, sum(line_amount) as sales_amount
    from `${PROJECT_ID}`.`c4_mart`.`fct_order_lines`
    where not is_cancelled
    group by product_id
),

seed as (
    select product_id from sales order by sales_amount desc, product_id limit 1
),

reach as (
    select distinct h1_product_id, h2_product_id
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c4_mart`.`c4_graph`
        MATCH (s:dim_product)<-[]-(:fct_order_lines)-[]->(o1:fct_orders)<-[]-(:fct_order_lines)-[]->(h1:dim_product)
              <-[]-(:fct_order_lines)-[]->(o2:fct_orders)<-[]-(:fct_order_lines)-[]->(h2:dim_product)
        WHERE NOT o1.is_cancelled AND NOT o2.is_cancelled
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
