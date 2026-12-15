select
  Customer_customer_name as customer_name,
  agg(Orders_total_amountX) as revenue,
  agg(Orders_order_count) as order_count
from graph_expand('dbt_graph_verify.shop_graph')
group by Customer_customer_name
