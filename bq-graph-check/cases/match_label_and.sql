select customer_id, amount
from graph_table(
  dbt_graph_verify.lb_shop
  match (o:Sale&Purchase)
  return o.customer_id as customer_id, o.amount as amount
)
