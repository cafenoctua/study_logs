-- 出どころ: dbt/analyses/c2/k1_daily_category_sales_c2_gql.sql（dbt compile したもの）
-- K1（C2: Raw Vault の上の Graph、GQL）: 2020-12 のカテゴリ別日次売上
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- GQL の MATCH はエッジを逆向きにもたどれるので、Hub の側の Satellite（注文・商品）にも1つのパターンで届く
select
    order_date,
    category,
    sum(line_amount) as sales_amount
from GRAPH_TABLE(
    `${PROJECT_ID}`.`c2_graph`.`c2_graph`
    MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
          (l)-[]->(p:hub_product)<-[]-(ps:sat_product_state_history)
    WHERE s.ledts IS NULL AND so.ledts IS NULL AND ps.ledts IS NULL
      AND so.order_status != 'cancelled'
      AND so.order_date BETWEEN DATE '2020-12-01' AND DATE '2020-12-31'
    COLUMNS (so.order_date, ps.category, s.line_amount)
)
group by order_date, category
order by order_date, category