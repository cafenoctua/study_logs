-- 出どころ: dbt/analyses/c2/g2_order_averages_c2_gql.sql（dbt compile したもの）
-- G2（C2: Raw Vault の上の Graph、GQL）: 1注文あたりの平均点数と平均注文額
-- 業務の定義は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- GQL からは Measures を参照できないので、明細の行を取り出して注文 ID を重複なしで数える
select
    round(sum(quantity) / count(distinct order_id), 4) as avg_items_per_order,
    round(sum(line_amount) / count(distinct order_id), 2) as avg_order_value
from GRAPH_TABLE(
    `${PROJECT_ID}`.`c2_graph`.`c2_graph`
    MATCH (s:sat_order_line_history)-[]->(l:link_order_product)-[]->(o:hub_order)<-[]-(so:sat_order_history)
    WHERE s.ledts IS NULL AND so.ledts IS NULL
      AND so.order_status != 'cancelled'
    COLUMNS (o.order_id, s.quantity, s.line_amount)
)