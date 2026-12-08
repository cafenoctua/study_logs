select order_id
from graph_table(
  dbt_graph_verify.lb_shop
  match (n:Sale&Person)
  return n.order_id as order_id
)
