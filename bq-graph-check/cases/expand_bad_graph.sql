select
  Customer_customer_name as customer_name,
  agg(Orders_total_amount) as revenue
from graph_expand('dbt_graph_verify.no_such_graph')
group by Customer_customer_name
