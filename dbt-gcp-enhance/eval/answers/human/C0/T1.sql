-- 出どころ: dbt/analyses/c0/t1_category_sales_at_order.sql（dbt compile したもの）
-- T1（C0: 素の SQL）: 2021-01 の売上を、購入した時点のカテゴリで集計
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
select
    v.category,
    sum(l.line_amount) as sales_amount
from `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l
inner join `${PROJECT_ID}`.`c1_star`.`dim_product_version` as v using (product_version_key)
where not l.is_cancelled
  and l.order_date between date '2021-01-01' and date '2021-01-31'
group by v.category
order by v.category