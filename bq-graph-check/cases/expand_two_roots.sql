select agg(Orders_total) as t
from graph_expand('dbt_graph_verify.ge_two_roots')
