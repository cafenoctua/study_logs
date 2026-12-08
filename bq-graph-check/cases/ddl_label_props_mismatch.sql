create property graph dbt_graph_verify.lb_tmp
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    label Entity properties (order_id),
  dbt_graph_verify.stg_customers as Customer key (customer_id)
    label Entity properties (customer_id)
)
