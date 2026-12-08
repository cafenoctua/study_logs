select x
from graph_table(
  dbt_graph_verify.lb_shop
  match (o:Sale)
  return o.nameX as x
)
