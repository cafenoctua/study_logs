-- 出どころ: dbt/analyses/c0/t2_quantity_around_price_change.sql（dbt compile したもの）
-- T2（C0: 素の SQL）: 定価の改定の前後で、同じ商品の販売数量はどう変わったか（改定がある商品ごと）
-- 業務の定義（販売数量の計算・除外する注文・前後の期間）は Knowledge Catalog の用語集を見る（README「description の書き方」）
with price_changes as (
    select
        product_id,
        valid_from as price_changed_at,
        date(valid_from, 'America/Los_Angeles') as price_changed_on,
        previous_list_price as price_before,
        list_price as price_after
    from `${PROJECT_ID}`.`c1_star`.`dim_product_version`
    where previous_list_price is not null
      and list_price != previous_list_price
),

quantities as (
    select
        c.product_id,
        sum(if(l.ordered_at < c.price_changed_at, l.quantity, 0)) as quantity_before,
        sum(if(l.ordered_at >= c.price_changed_at, l.quantity, 0)) as quantity_after
    from price_changes as c
    inner join `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l using (product_id)
    where not l.is_cancelled
    group by c.product_id
)

select
    c.product_id,
    c.price_changed_on,
    c.price_before,
    c.price_after,
    coalesce(q.quantity_before, 0) as quantity_before,
    coalesce(q.quantity_after, 0) as quantity_after
from price_changes as c
left join quantities as q using (product_id)
order by c.product_id