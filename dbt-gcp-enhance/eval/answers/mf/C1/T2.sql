-- T2（MetricFlow）: mf query が書いた SQL（--explain）2本を、前後に分ける SQL でつないだもの
-- 1. 版の一覧（metric なし、dimension だけ）:
--    mf query --group-by product_version__product_id,product_version__valid_from,product_version__list_price,product_version__previous_list_price --explain
-- 2. 版ごとの販売数量:
--    mf query --metrics quantity_not_cancelled --group-by product_version__product_id,product_version__valid_from --explain
-- mf だけでは「改定の前と後」に分けられない（改定は版と版の比較、前後は版の集合）。そこは Measures と同じく外の SQL で書く
-- valid_from は semantic model の granularity が day なので、mf からは日（UTC）までしか取れない（__second は指定できない）
with versions as (
    SELECT
      TIMESTAMP_TRUNC(valid_from, day) AS product_version__valid_from__day
      , product_id AS product_version__product_id
      , list_price AS product_version__list_price
      , previous_list_price AS product_version__previous_list_price
    FROM `${PROJECT_ID}`.`c1_star`.`dim_product_version` dim_product_version_src_10000
    GROUP BY
      product_version__valid_from__day
      , product_version__product_id
      , product_version__list_price
      , product_version__previous_list_price
    
),

version_quantities as (
    SELECT
      TIMESTAMP_TRUNC(dim_product_version_src_10000.valid_from, day) AS product_version__valid_from__day
      , dim_product_version_src_10000.product_id AS product_version__product_id
      , SUM(subq_1.__quantity_not_cancelled) AS quantity_not_cancelled
    FROM (
      SELECT
        product_version_key AS product_version
        , case when not is_cancelled then quantity else 0 end AS __quantity_not_cancelled
      FROM `${PROJECT_ID}`.`c1_star`.`fct_order_lines` fct_order_lines_src_10000
    ) subq_1
    LEFT OUTER JOIN
      `${PROJECT_ID}`.`c1_star`.`dim_product_version` dim_product_version_src_10000
    ON
      subq_1.product_version = dim_product_version_src_10000.product_version_key
    GROUP BY
      product_version__valid_from__day
      , product_version__product_id
    
),

price_changes as (
    select
        product_version__product_id as product_id,
        product_version__valid_from__day as price_changed_at,
        product_version__previous_list_price as price_before,
        product_version__list_price as price_after
    from versions
    where product_version__previous_list_price is not null
      and product_version__list_price != product_version__previous_list_price
)

select
    c.product_id,
    c.price_before,
    c.price_after,
    coalesce(sum(if(q.product_version__valid_from__day < c.price_changed_at, q.quantity_not_cancelled, 0)), 0) as quantity_before,
    coalesce(sum(if(q.product_version__valid_from__day >= c.price_changed_at, q.quantity_not_cancelled, 0)), 0) as quantity_after
from price_changes as c
left join version_quantities as q on q.product_version__product_id = c.product_id
group by c.product_id, c.price_before, c.price_after
