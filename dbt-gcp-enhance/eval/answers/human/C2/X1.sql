-- X1（C2: Raw Vault の上の Graph、GQL）: 注文した端末とは別の、同じ人物の端末で同じカテゴリを閲覧していた明細
-- 明細 → 注文 → 端末 → 会員 → 代表の会員 と、閲覧 → イベント → 別の端末 → 会員 → 同じ代表の会員 を1つの MATCH でつなぐ
-- カテゴリは商品の今の Satellite（ledts IS NULL）。同じ端末が同じ人物の2会員 ID に紐づくと同じ明細が何度も出るので、重複を除く
with cross_lines as (
    select distinct person_member_id, order_id, line_number, line_amount, category
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(:link_order_device)-[]->(d:hub_device)<-[]-(:link_member_device)-[]->(:hub_member)
                <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member),
              (l)-[]->(:hub_product)<-[]-(ps:sat_product_state_history),
              (i:nh_link_ga4_event_item)-[]->(e:nh_link_ga4_event)-[]->(vd:hub_device)<-[]-(:link_member_device)-[]->(:hub_member)
                <-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm),
              (i)-[]->(:hub_product)<-[]-(vps:sat_product_state_history)
        WHERE s.ledts IS NULL AND so.ledts IS NULL AND ps.ledts IS NULL AND vps.ledts IS NULL
          AND so.order_status != 'cancelled'
          AND e.event_name = 'view_item'
          AND vd.user_pseudo_id != d.user_pseudo_id
          AND vps.category = ps.category
        COLUMNS (pm.member_id AS person_member_id, o.order_id, l.line_number, s.line_amount, ps.category)
    )
)

select
    category,
    count(distinct person_member_id) as persons,
    count(*) as lines,
    sum(line_amount) as sales_amount
from cross_lines
group by category
