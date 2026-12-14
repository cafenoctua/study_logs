-- 出どころ: dbt/analyses/c0/k2_category_view_to_purchase_cvr.sql（dbt compile したもの）
-- K2（C0: 素の SQL）: カテゴリ別の「閲覧 → 購入」CVR（期間全体）
-- 業務の定義（閲覧者・購入者・CVR の数え方、除外する注文、カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
with viewers as (
    select distinct p.category, v.user_pseudo_id
    from `${PROJECT_ID}`.`c1_star`.`fct_item_views` as v
    inner join `${PROJECT_ID}`.`c1_star`.`dim_product` as p using (product_id)
),

purchasers as (
    select distinct p.category, l.user_pseudo_id
    from `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l
    inner join `${PROJECT_ID}`.`c1_star`.`dim_product` as p using (product_id)
    where not l.is_cancelled
)

select
    v.category,
    count(*) as viewers,
    count(p.user_pseudo_id) as purchasers,
    round(safe_divide(count(p.user_pseudo_id), count(*)), 6) as cvr
from viewers as v
left join purchasers as p using (category, user_pseudo_id)
group by v.category
order by v.category