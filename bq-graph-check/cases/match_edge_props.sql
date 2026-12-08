select order_id, paid, placed_order_id, customer_name
from graph_table(
  dbt_graph_verify.lb_edge_props
  match (o:Orders)-[e:Placed]->(c:Customer)
  return o.order_id as order_id, e.paid as paid, e.placed_order_id as placed_order_id, c.customer_name as customer_name
)
