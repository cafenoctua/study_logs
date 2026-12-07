select customer_name, order_id, amount
from graph_table(
  dbt_graph_verify.no_such_graph
  match (o:Orders)-[:OrderToCustomer]->(c:Customer)
  return c.customer_name as customer_name, o.order_id as order_id, o.amount as amount
)
