select customer_name, amount
from graph_table(
  dbt_graph_verify.shop_graph
  match (o:Orders)-[:OrderToCustomer]->(c:Customer)
  where c.customer_name > 100
  return c.customer_name as customer_name, o.amount as amount
)
