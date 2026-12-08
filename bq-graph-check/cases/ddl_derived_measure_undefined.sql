create property graph dbt_graph_verify.dm_case_graph
node tables (
  dbt_graph_verify.stg_orders as Orders
    key (order_id)
    properties (
      order_id, amount,
      measure(sum(amount)) as total_amount,
      measure(agg(total_amount) / agg(order_cnt)) as avg_amount
    )
)
