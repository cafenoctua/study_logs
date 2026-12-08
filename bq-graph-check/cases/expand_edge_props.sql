select * except (Orders_total_amount)
from graph_expand('dbt_graph_verify.lb_edge_props')
