select
  Customer_customer_name as customer_name,
  Orders_avg_amount as avg_amount
from graph_expand('dbt_graph_verify.dm_shop_graph')
