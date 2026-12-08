select order_id
from graph_table(
  dbt_graph_verify.lb_shop
  match (o:Orders)
  return o.order_id as order_id
)
