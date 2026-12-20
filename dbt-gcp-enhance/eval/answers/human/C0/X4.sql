-- X4（C0: スター + 素の SQL）: 売上が最大の商品から、共購買を2段までたどった到達範囲
-- 段ごとに「注文 × 商品」の自己結合を1回ずつ書く。段数を増やすと自己結合も増える
with op as (
    select distinct order_id, product_id
    from `${PROJECT_ID}`.`c1_star`.`fct_order_lines`
    where not is_cancelled
),

sales as (
    select product_id, sum(line_amount) as sales_amount
    from `${PROJECT_ID}`.`c1_star`.`fct_order_lines`
    where not is_cancelled
    group by product_id
),

seed as (
    select product_id from sales order by sales_amount desc, product_id limit 1
),

hop1 as (
    select distinct b.product_id
    from seed as s
    inner join op as a on a.product_id = s.product_id
    inner join op as b on b.order_id = a.order_id
    where b.product_id != s.product_id
),

hop2 as (
    select distinct b.product_id
    from hop1 as h
    inner join op as a on a.product_id = h.product_id
    inner join op as b on b.order_id = a.order_id
    where b.product_id not in (select product_id from seed)
      and b.product_id not in (select product_id from hop1)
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
