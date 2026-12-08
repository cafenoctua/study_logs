create property graph dbt_graph_verify.lb_tmp
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    label A properties (order_id as x)
    label B properties (amount as x)
)
