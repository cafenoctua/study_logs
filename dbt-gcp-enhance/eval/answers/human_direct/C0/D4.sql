-- D4（C0・C1・C4: 公開層の中で解ける）: 税額・送料は Mart の fct_orders に列としてある（Graph のプロパティと Measures にはない）
select
    m.member_rank,
    count(*) as orders,
    sum(o.tax_amount) as tax_amount,
    sum(o.shipping_fee) as shipping_fee,
    round(sum(o.shipping_fee) / count(*), 2) as shipping_fee_per_order
from `${PROJECT_ID}`.`c1_star`.`fct_orders` as o
inner join `${PROJECT_ID}`.`c1_star`.`dim_member` as m using (person_key)
where not o.is_cancelled
group by m.member_rank
