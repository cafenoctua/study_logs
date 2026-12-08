select * except (Orders_total_amount, Orders_order_count)
from graph_expand('dbt_graph_verify.shop_graph')
