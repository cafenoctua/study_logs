select paid, order_id
from graph_table(
  dbt_graph_verify.lb_shop
  match ()-[e]->()
  return e.paid as paid, e.order_id as order_id
)
