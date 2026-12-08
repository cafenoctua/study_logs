create property graph dbt_graph_verify.lb_tmp
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    properties (amount as v),
  dbt_graph_verify.stg_customers as Customer key (customer_id)
    properties (customer_name as v)
)
