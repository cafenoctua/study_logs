-- X1（C1: スターの Graph、GQL）: 注文した端末とは別の、同じ人物の端末で同じカテゴリを閲覧していた明細
-- 明細 → 注文 → 人物 と、閲覧 → セッション（人物）・閲覧 → 商品 を1つの MATCH でたどり、人物とカテゴリで突き合わせる
-- セッションと人物の間にエッジはない（fct_sessions.person_key はプロパティ）ので、WHERE で person_key をそろえる
with cross_lines as (
    select distinct person_key, order_line_id, line_amount, category
    from GRAPH_TABLE(
        `${PROJECT_ID}`.`c1_star`.`c1_graph`
        MATCH (p:dim_product)<-[]-(l:fct_order_lines)-[]->(o:fct_orders)-[]->(m:dim_member),
              (vp:dim_product)<-[]-(:fct_item_views)-[]->(s:fct_sessions)
        WHERE NOT o.is_cancelled
          AND s.person_key = m.person_key
          AND s.user_pseudo_id != o.user_pseudo_id
          AND vp.category = p.category
        COLUMNS (m.person_key, l.order_line_id, l.line_amount, p.category)
    )
)

select
    category,
    count(distinct person_key) as persons,
    count(*) as lines,
    sum(line_amount) as sales_amount
from cross_lines
group by category
