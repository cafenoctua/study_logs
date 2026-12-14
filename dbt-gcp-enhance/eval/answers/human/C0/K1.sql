-- 出どころ: dbt/analyses/c0/k1_daily_category_sales.sql（dbt compile したもの）
-- K1（C0: 素の SQL）: 2020-12 のカテゴリ別日次売上
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
select
    l.order_date,
    p.category,
    sum(l.line_amount) as sales_amount
from `${PROJECT_ID}`.`c1_star`.`fct_order_lines` as l
inner join `${PROJECT_ID}`.`c1_star`.`dim_product` as p using (product_id)
where not l.is_cancelled
  and l.order_date between date '2020-12-01' and date '2020-12-31'
group by l.order_date, p.category
order by l.order_date, p.category