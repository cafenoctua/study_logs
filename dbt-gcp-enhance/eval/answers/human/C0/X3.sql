-- X3（C0: スター + 素の SQL）: 同じ注文で一緒に買われた商品ペアのトップ5と、どちらかを返品した注文の割合
-- 明細を注文で自己結合してペアを作る。同じ注文に同じ商品の明細が複数あるので、先に注文 × 商品にまとめる
with order_products as (
    select
        l.order_id,
        l.product_id,
        logical_or(r.return_id is not null) as returned
    from `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l
    left join `${PROJECT_ID}`.`c1_star`.`fct_returns` as r using (order_line_id)
    where not l.is_cancelled
    group by l.order_id, l.product_id
),

pairs as (
    select
        a.product_id as product_a,
        b.product_id as product_b,
        count(*) as orders,
        round(countif(a.returned or b.returned) / count(*), 4) as return_order_rate
    from order_products as a
    inner join order_products as b on a.order_id = b.order_id and a.product_id < b.product_id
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
