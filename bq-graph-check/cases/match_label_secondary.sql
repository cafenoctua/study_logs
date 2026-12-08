select amount, paid, name
from graph_table(
  dbt_graph_verify.lb_shop
  match (o:Sale)-[e:PlacedBy]->(c:Person)
  return o.amount as amount, e.paid as paid, c.name as name
)
