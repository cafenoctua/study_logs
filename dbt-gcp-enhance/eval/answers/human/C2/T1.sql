-- 出どころ: dbt/analyses/c2/t1_category_sales_at_order_c2_gql.sql（dbt compile したもの）
-- T1（C2: Raw Vault の上の Graph、GQL）: 2021-01 の売上を、購入した時点のカテゴリで集計
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 商品の版（sat_product_history）を、注文の時刻が版の有効期間に入るものに MATCH の WHERE で絞る
select
    category,
    sum(line_amount) as sales_amount
from GRAPH_TABLE(
    `${PROJECT_ID}`.`c2_graph`.`c2_graph`
    MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history),
          (l)-[]->(p:hub_product)<-[]-(pv:sat_product_history)
    WHERE s.ledts IS NULL AND so.ledts IS NULL AND pv.ledts IS NULL
      AND so.order_status != 'cancelled'
      AND so.order_date BETWEEN DATE '2021-01-01' AND DATE '2021-01-31'
      AND so.ordered_at >= pv.effective_from
      AND (pv.effective_to IS NULL OR so.ordered_at < pv.effective_to)
    COLUMNS (pv.category, s.line_amount)
)
group by category
order by category