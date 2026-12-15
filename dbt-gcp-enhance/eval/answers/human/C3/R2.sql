-- 出どころ: dbt/analyses/c3/r2_next_order_products_c3.sql（dbt compile したもの）
-- R2（C3: Information Mart のテーブル）: 名寄せ後の会員（人物）単位で、商品 X を買った人が次の注文で買った商品のトップ5
-- 業務の定義（人物・対象の注文・X の選び方・順位の付け方）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 明細（fct_order_lines）が person_key・ordered_at・is_cancelled を持つので、1つのテーブルから組める。注文の順番と「次の注文」はウィンドウ関数で出す
with person_lines as (
    select person_key, order_id, ordered_at, product_id
    from `${PROJECT_ID}`.`c3_mart`.`fct_order_lines`
    where person_key is not null and not is_cancelled
),

person_orders as (
    select
        person_key,
        order_id,
        row_number() over (partition by person_key order by ordered_at, order_id) as seq
    from (select distinct person_key, order_id, ordered_at from person_lines)
),

lines_seq as (
    select l.person_key, l.product_id, o.seq
    from person_lines as l
    inner join person_orders as o using (person_key, order_id)
),

first_buy as (
    select person_key, product_id, min(seq) as first_seq
    from lines_seq
    group by person_key, product_id
),

next_items as (
    select distinct
        f.product_id as anchor_product_id,
        f.person_key,
        n.product_id as next_product_id
    from first_buy as f
    inner join lines_seq as n
        on n.person_key = f.person_key
        and n.seq = f.first_seq + 1
    where n.product_id != f.product_id
),

anchor as (
    select anchor_product_id, count(distinct person_key) as anchor_persons
    from next_items
    group by anchor_product_id
    order by anchor_persons desc, anchor_product_id
    limit 1
),

ranked as (
    select n.anchor_product_id, n.next_product_id as product_id, count(distinct n.person_key) as persons
    from next_items as n
    inner join anchor as a using (anchor_product_id)
    group by n.anchor_product_id, n.next_product_id
)

select
    anchor_product_id,
    row_number() over (order by persons desc, product_id) as rank_no,
    product_id,
    persons
from ranked
qualify rank_no <= 5
order by rank_no