select customer_name, order_id, other_order_id
from graph_table(
  dbt_graph_verify.shop_graph
  match (o:Orders)-[:OrderToCustomer]->(c:Customer)<-[:OrderToCustomer]-(o2:Orders)
  return c.customer_name as customer_name, o.order_id as order_id, o2.order_id as other_order_id
)
