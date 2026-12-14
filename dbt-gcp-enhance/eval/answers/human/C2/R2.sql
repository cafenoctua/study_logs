-- 出どころ: dbt/analyses/c2/r2_next_order_products_c2_gql.sql（dbt compile したもの）
-- R2（C2: Raw Vault の上の Graph、GQL）: 名寄せ後の会員（人物）単位で、商品 X を買った人が次の注文で買った商品のトップ5
-- 業務の定義（人物・対象の注文・X の選び方・順位の付け方）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 明細 → 注文 → 端末 → 会員 → 代表の会員（sal_member）と、明細 → 商品を、1つの MATCH でたどる。注文の順番と「次の注文」は SQL で出す
-- 同じ端末が同じ人物の2つの会員 ID に紐づくと同じ明細が2回出るので、重複を除く
with person_lines as (
    select distinct *
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(:link_order_device)-[]->(:hub_device)<-[]-(:link_member_device)-[]->(:hub_member)
                <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member),
              (l)-[]->(p:hub_product)
        WHERE s.ledts IS NULL AND so.ledts IS NULL
          AND so.order_status != 'cancelled'
        COLUMNS (pm.member_id AS person_member_id, o.order_id, so.ordered_at, p.product_id)
    )
),

person_orders as (
    select
        person_member_id,
        order_id,
        row_number() over (partition by person_member_id order by ordered_at, order_id) as seq
    from (select distinct person_member_id, order_id, ordered_at from person_lines)
),

lines_seq as (
    select l.person_member_id, l.product_id, o.seq
    from person_lines as l
    inner join person_orders as o using (person_member_id, order_id)
),

first_buy as (
    select person_member_id, product_id, min(seq) as first_seq
    from lines_seq
    group by person_member_id, product_id
),

next_items as (
    select distinct
        f.product_id as anchor_product_id,
        f.person_member_id,
        n.product_id as next_product_id
    from first_buy as f
    inner join lines_seq as n
        on n.person_member_id = f.person_member_id
        and n.seq = f.first_seq + 1
    where n.product_id != f.product_id
),

anchor as (
    select anchor_product_id, count(distinct person_member_id) as anchor_persons
    from next_items
    group by anchor_product_id
    order by anchor_persons desc, anchor_product_id
    limit 1
),

ranked as (
    select n.anchor_product_id, n.next_product_id as product_id, count(distinct n.person_member_id) as persons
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