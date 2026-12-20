-- X1（C0: スター + 素の SQL）: 注文した端末とは別の、同じ人物の端末で同じカテゴリを閲覧していた明細
-- 端末 → 人物は fct_sessions（user_pseudo_id, person_key）から取る。閲覧は fct_item_views、カテゴリは dim_product
with device_person as (
    select distinct user_pseudo_id, person_key
    from `${PROJECT_ID}`.`c1_star`.`fct_sessions`
    where person_key is not null
),

person_views as (
    select distinct dp.person_key, v.user_pseudo_id, p.category
    from `${PROJECT_ID}`.`c1_star`.`fct_item_views` as v
    inner join `${PROJECT_ID}`.`c1_star`.`dim_product` as p using (product_id)
    inner join device_person as dp using (user_pseudo_id)
),

buyer_lines as (
    select o.person_key, o.user_pseudo_id, l.order_line_id, l.line_amount, p.category
    from `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l
    inner join `${PROJECT_ID}`.`c1_star`.`fct_orders` as o using (order_id)
    inner join `${PROJECT_ID}`.`c1_star`.`dim_product` as p on p.product_id = l.product_id
    where not o.is_cancelled and o.person_key is not null
)

select
    b.category,
    count(distinct b.person_key) as persons,
    count(*) as lines,
    sum(b.line_amount) as sales_amount
from buyer_lines as b
where exists (
    select 1 from person_views as v
    where v.person_key = b.person_key
      and v.user_pseudo_id != b.user_pseudo_id
      and v.category = b.category
)
group by b.category
