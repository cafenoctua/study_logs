create property graph dbt_graph_verify.ddl_case_graph
node tables (
  dbt_graph_verify.stg_orders as Orders
    key (order_id)
    properties (
      order_id, amount as amt,
      measure(sum(amt)) as total_amount
    )
)
