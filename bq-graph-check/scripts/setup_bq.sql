-- GRAPH_EXPAND の入力制約を BigQuery の dry run で検証するための graph（cafenoctua/notes#95）。
-- dataset dbt_graph_verify に stg_orders / stg_customers / shop_graph（cases/ddl_ok.sql）がある前提で、
-- 新しい名前の graph だけを作る（既存オブジェクトは上書きしない）。
-- 実行例: bq --project_id=<project> query --nouse_legacy_sql < scripts/setup_bq.sql
-- tests/graph_expand_constraints.rs はこのファイルの DDL をローカルのカタログに登録して使う。

-- measure の式はプロパティしか参照できない（列を直接参照すると
-- "Columns are not supported in graph measure property expressions"）ので amount もプロパティにする。
-- root（入次数 0 の node）が 2 つ: edge が無く Orders と Customer の両方が root
create property graph if not exists dbt_graph_verify.ge_two_roots
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id) properties (order_id, amount, measure(sum(amount)) as total),
  dbt_graph_verify.stg_customers as Customer key (customer_id) properties (customer_id)
);

-- Customer の入次数が 2（Orders -> Customer, Orders2 -> Customer）。root も Orders / Orders2 の 2 つになる
create property graph if not exists dbt_graph_verify.ge_in_degree2
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id) properties (order_id, customer_id),
  dbt_graph_verify.stg_orders as Orders2 key (order_id) properties (order_id as order_id2),
  dbt_graph_verify.stg_customers as Customer key (customer_id) properties (customer_id)
)
edge tables (
  dbt_graph_verify.stg_orders as E1 key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references Customer (customer_id) no properties,
  dbt_graph_verify.stg_orders as E2 key (order_id)
    source key (order_id) references Orders2 (order_id)
    destination key (customer_id) references Customer (customer_id) no properties
);

-- root は Orders の 1 つだけで、Hub の入次数が 2（Orders -> CustA -> Hub, Orders -> CustB -> Hub）
create property graph if not exists dbt_graph_verify.ge_in_degree2_one_root
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id) properties (order_id, customer_id),
  dbt_graph_verify.stg_customers as CustA key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_customers as CustB key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_customers as Hub key (customer_id) properties (customer_id)
)
edge tables (
  dbt_graph_verify.stg_orders as ToA key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references CustA (customer_id) no properties,
  dbt_graph_verify.stg_orders as ToB key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references CustB (customer_id) no properties,
  dbt_graph_verify.stg_customers as AToHub key (customer_id)
    source key (customer_id) references CustA (customer_id)
    destination key (customer_id) references Hub (customer_id) no properties,
  dbt_graph_verify.stg_customers as BToHub key (customer_id)
    source key (customer_id) references CustB (customer_id)
    destination key (customer_id) references Hub (customer_id) no properties
);

-- 派生 measure（AGG で同じ element の measure を参照する measure）。cafenoctua/notes#98
-- 後ろで定義した measure も参照でき、派生 measure を参照する派生 measure も書ける
create property graph if not exists dbt_graph_verify.dm_shop_graph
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
    ),
  dbt_graph_verify.stg_customers as Customer
    key (customer_id)
    properties (customer_id, customer_name)
)
edge tables (
  dbt_graph_verify.stg_orders as OrderToCustomer
    key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references Customer (customer_id)
    no properties
);
