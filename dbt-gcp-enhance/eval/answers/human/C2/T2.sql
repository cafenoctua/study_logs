-- 出どころ: dbt/analyses/c2/t2_quantity_around_price_change_c2_gql.sql（dbt compile したもの）
-- T2（C2: Raw Vault の上の Graph、GQL）: 定価の改定の前後で、同じ商品の販売数量はどう変わったか（改定がある商品ごと）
-- 業務の定義（販売数量の計算・除外する注文・前後の期間）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 版と明細を MATCH で取り出し、1つ前の版の定価（LAG）と改定の前後への振り分けは SQL で書く
with versions as (
    select
        product_id,
        effective_from,
        list_price,
        lag(list_price) over (partition by product_id order by effective_from) as previous_list_price
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (pv:sat_product_history)-[]->(p:hub_product)
        WHERE pv.ledts IS NULL
        COLUMNS (p.product_id, pv.effective_from, pv.list_price)
    )
),

price_changes as (
    select
        product_id,
        effective_from as price_changed_at,
        date(effective_from, 'America/Los_Angeles') as price_changed_on,
        previous_list_price as price_before,
        list_price as price_after
    from versions
    where previous_list_price is not null
      and list_price != previous_list_price
),

lines as (
    select product_id, ordered_at, quantity
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (l)-[]->(p:hub_product)
        WHERE s.ledts IS NULL AND so.ledts IS NULL
          AND so.order_status != 'cancelled'
        COLUMNS (p.product_id, so.ordered_at, s.quantity)
    )
)

select
    c.product_id,
    c.price_changed_on,
    c.price_before,
    c.price_after,
    coalesce(sum(if(l.ordered_at < c.price_changed_at, l.quantity, 0)), 0) as quantity_before,
    coalesce(sum(if(l.ordered_at >= c.price_changed_at, l.quantity, 0)), 0) as quantity_after
from price_changes as c
left join lines as l using (product_id)
group by c.product_id, c.price_changed_on, c.price_before, c.price_after
order by c.product_id