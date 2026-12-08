select id, amount
from graph_table(
  dbt_graph_verify.lb_shared
  match (n:Entity)
  return n.id as id, n.amount as amount
)
