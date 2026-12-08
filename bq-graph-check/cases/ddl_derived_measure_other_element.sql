create property graph dbt_graph_verify.dm_case_graph
node tables (
  dbt_graph_verify.stg_orders as Orders
    key (order_id)
    properties (order_id, customer_id, amount, measure(sum(amount)) as total_amount),
  dbt_graph_verify.stg_customers as Customer
    key (customer_id)
    properties (customer_id, measure(agg(total_amount)) as customer_total)
)
edge tables (
  dbt_graph_verify.stg_orders as OrderToCustomer
    key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references Customer (customer_id)
    no properties
)
