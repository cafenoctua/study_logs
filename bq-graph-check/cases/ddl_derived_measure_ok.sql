create property graph dbt_graph_verify.dm_case_graph
node tables (
  dbt_graph_verify.stg_orders as Orders
    key (order_id)
    properties (
      order_id, customer_id, amount,
      measure(agg(total_amount) / agg(order_count)) as avg_amount,
      measure(sum(amount)) as total_amount,
      measure(count(order_id)) as order_count,
      measure(agg(order_count) / count(distinct customer_id)) as orders_per_customer,
      measure(agg(avg_amount) * 2) as double_avg_amount
    )
)
