create property graph dbt_graph_verify.dm_case_graph
node tables (
  dbt_graph_verify.stg_orders as Orders
    key (order_id)
    properties (
      order_id, amount,
      measure(agg(no_such) + agg(m2)) as m1,
      measure(agg(m1)) as m2
    )
)
