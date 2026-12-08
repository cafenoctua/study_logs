select customer_name, name
from graph_table(
  dbt_graph_verify.lb_shop
  match (c:Customer)
  return c.customer_name as customer_name, c.name as name
)
