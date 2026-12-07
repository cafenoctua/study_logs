select Customer_customer_name, Orders_total_amount
from graph_expand('dbt_graph_verify.shop_graph')
