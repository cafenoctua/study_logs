create property graph dbt_graph_verify.lb_tmp
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    default label properties (order_id)
    label Orders properties (amount)
)
