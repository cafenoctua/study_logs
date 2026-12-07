select customer_name, order_id, amount
from graph_table(
  dbt_graph_verify.shop_graph
  match (o:Orders)-[:OrderToCustomer]->(c:Customer)
  return c.nameX as customer_name, o.order_id as order_id, o.amount as amount
)
