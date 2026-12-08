select name
from graph_table(
  dbt_graph_verify.lb_shop
  match (n:Sale|Person)
  return n.name as name
)
