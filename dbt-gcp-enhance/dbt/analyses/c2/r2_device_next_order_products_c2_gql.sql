{{ config(static_analysis='off') }}
-- R2 の形（C2: Raw Vault の上の Graph、GQL）: 商品 X を買った端末が、次の注文で買った商品のトップ5
-- フェーズ A には会員（CRM）がないので、人物の代わりに端末で数える。フェーズ B（cafenoctua/notes#129）で、会員 → 端末のパターンを前に足す
-- 業務の定義（対象の注文・X の選び方・順位の付け方）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 明細 → 注文 → 端末（link_order_device）と、明細 → 商品を、1つの MATCH でたどる。注文の順番と「次の注文」は SQL で出す
with device_lines as (
    select *
    from GRAPH_TABLE(
        {{ ref('c2_graph') }}
        MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(od:link_order_device)-[]->(d:hub_device),
              (l)-[]->(p:hub_product)
        WHERE s.ledts IS NULL AND so.ledts IS NULL
          AND so.order_status != 'cancelled'
        COLUMNS (d.user_pseudo_id, o.order_id, so.ordered_at, p.product_id)
    )
),

device_orders as (
    select
        user_pseudo_id,
        order_id,
        row_number() over (partition by user_pseudo_id order by ordered_at, order_id) as seq
    from (select distinct user_pseudo_id, order_id, ordered_at from device_lines)
),

lines_seq as (
    select l.user_pseudo_id, l.product_id, o.seq
    from device_lines as l
    inner join device_orders as o using (user_pseudo_id, order_id)
),

first_buy as (
    select user_pseudo_id, product_id, min(seq) as first_seq
    from lines_seq
    group by user_pseudo_id, product_id
),

next_items as (
    select distinct
        f.product_id as anchor_product_id,
        f.user_pseudo_id,
        n.product_id as next_product_id
    from first_buy as f
    inner join lines_seq as n
        on n.user_pseudo_id = f.user_pseudo_id
        and n.seq = f.first_seq + 1
    where n.product_id != f.product_id
),

anchor as (
    select anchor_product_id, count(distinct user_pseudo_id) as anchor_devices
    from next_items
    group by anchor_product_id
    order by anchor_devices desc, anchor_product_id
    limit 1
),

ranked as (
    select n.anchor_product_id, n.next_product_id as product_id, count(distinct n.user_pseudo_id) as devices
    from next_items as n
    inner join anchor as a using (anchor_product_id)
    group by n.anchor_product_id, n.next_product_id
)

select
    anchor_product_id,
    row_number() over (order by devices desc, product_id) as rank_no,
    product_id,
    devices
from ranked
qualify rank_no <= 5
order by rank_no
