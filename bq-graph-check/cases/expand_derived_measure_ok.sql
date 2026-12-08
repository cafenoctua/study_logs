select
  Customer_customer_name as customer_name,
  agg(Orders_avg_amount) as avg_amount,
  agg(Orders_orders_per_customer) as orders_per_customer,
  agg(Orders_double_avg_amount) as double_avg_amount
from graph_expand('dbt_graph_verify.dm_shop_graph')
group by Customer_customer_name
