-- 出どころ: dbt/analyses/c0/g2_order_averages.sql（ref を公開層の名前にしたもの）
-- G2（C0: 素の SQL）: 1注文あたりの平均点数と平均注文額
-- 業務の定義は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 明細の粒度で数量と金額を足し、注文数は明細から数え直す（fct_orders と JOIN すると明細の数だけ注文が増える）
select
    round(sum(quantity) / count(distinct order_id), 4) as avg_items_per_order,
    round(sum(line_amount) / count(distinct order_id), 2) as avg_order_value
from `${PROJECT_ID}`.`c1_star`.`fct_order_lines`
where not is_cancelled
  and order_date between date '2020-11-01' and date '2021-01-31'
