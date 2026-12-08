select
  Customer_customer_name as customer_name,
  agg(Orders_amount) as revenue
from graph_expand('dbt_graph_verify.shop_graph')
group by Customer_customer_name
