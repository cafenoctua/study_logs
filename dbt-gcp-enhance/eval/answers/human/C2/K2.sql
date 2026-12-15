-- 出どころ: dbt/analyses/c2/k2_category_view_to_purchase_cvr_c2_gql.sql（dbt compile したもの）
-- K2（C2: Raw Vault の上の Graph、GQL）: カテゴリ別の「閲覧 → 購入」CVR（期間全体）
-- 業務の定義（閲覧者・購入者・CVR の数え方、除外する注文、カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 閲覧（items → イベント → 端末）と注文（明細 → 注文 → 端末）を、それぞれ1つの MATCH でたどり、カテゴリ × 端末で突き合わせる
with viewers as (
    select distinct category, user_pseudo_id
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (i:nh_link_ga4_event_item)-[]->(e:nh_link_ga4_event)-[]->(d:hub_device),
              (i)-[]->(p:hub_product)<-[]-(ps:sat_product_state_history)
        WHERE e.event_name = 'view_item' AND ps.ledts IS NULL
        COLUMNS (ps.category, d.user_pseudo_id)
    )
),

purchasers as (
    select distinct category, user_pseudo_id
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c2_graph`.`c2_graph`
        MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
              (o)<-[]-(od:link_order_device)-[]->(d:hub_device),
              (l)-[]->(p:hub_product)<-[]-(ps:sat_product_state_history)
        WHERE s.ledts IS NULL AND so.ledts IS NULL AND ps.ledts IS NULL
          AND so.order_status != 'cancelled'
        COLUMNS (ps.category, d.user_pseudo_id)
    )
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