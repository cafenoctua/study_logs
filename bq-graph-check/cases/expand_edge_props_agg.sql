select
  Customer_customer_name,
  agg(Orders_total_amount) as total,
  sum(Placed_paid) as paid
from graph_expand('dbt_graph_verify.lb_edge_props')
group by Customer_customer_name
