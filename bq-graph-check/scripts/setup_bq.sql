-- BigQuery の dry run で検証するための graph（GRAPH_EXPAND の入力制約: cafenoctua/notes#95、ラベル: #97）。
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

-- ここから LABEL 句・複数ラベル・edge プロパティの検証用 graph（cafenoctua/notes#97）。
-- 複数ラベル: Orders は default label を持たず Sale / Purchase のみ。Customer は default label + Person。
-- edge は default label を持たず PlacedBy ラベルでプロパティを公開する。
create property graph if not exists dbt_graph_verify.lb_shop
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    label Sale properties (order_id, amount)
    label Purchase properties (order_id, customer_id),
  dbt_graph_verify.stg_customers as Customer key (customer_id)
    default label properties (customer_id, customer_name)
    label Person properties (customer_name as name)
)
edge tables (
  dbt_graph_verify.stg_orders as Placed key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references Customer (customer_id)
    label PlacedBy properties (amount as paid, order_id)
)
;

-- default label のみで、edge がプロパティを持つ graph（Orders には measure もある）
create property graph if not exists dbt_graph_verify.lb_edge_props
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    properties (order_id, amount, measure(sum(amount)) as total_amount),
  dbt_graph_verify.stg_customers as Customer key (customer_id)
    properties (customer_id, customer_name)
)
edge tables (
  dbt_graph_verify.stg_orders as Placed key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references Customer (customer_id)
    properties (amount as paid, order_id as placed_order_id)
)
;

-- edge の KEY 列（amount）がプロパティにない: GRAPH_EXPAND は edge の列の後ろに KEY 列を足す
create property graph if not exists dbt_graph_verify.lb_edge_key
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    properties (order_id),
  dbt_graph_verify.stg_customers as Customer key (customer_id)
    properties (customer_id)
)
edge tables (
  dbt_graph_verify.stg_orders as Placed key (amount)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references Customer (customer_id)
    properties (amount as paid)
)
;

-- node の KEY 列がプロパティにない: GRAPH_EXPAND は node の列の後ろに KEY 列を足す
create property graph if not exists dbt_graph_verify.lb_node_key
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    properties (amount),
  dbt_graph_verify.stg_customers as Customer key (customer_id)
    properties (customer_name)
)
edge tables (
  dbt_graph_verify.stg_orders as Placed key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references Customer (customer_id)
    no properties
)
;

-- 枝分かれ（Orders -> CustA -> X、Orders -> CustB）: GRAPH_EXPAND の列は幅優先の順に並ぶ
create property graph if not exists dbt_graph_verify.lb_branch
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id) properties (order_id),
  dbt_graph_verify.stg_customers as CustA key (customer_id) properties (customer_id as a_id),
  dbt_graph_verify.stg_customers as CustB key (customer_id) properties (customer_id as b_id),
  dbt_graph_verify.stg_customers as X key (customer_id) properties (customer_name as x_name)
)
edge tables (
  dbt_graph_verify.stg_orders as ToA key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references CustA (customer_id) properties (amount as to_a_amount),
  dbt_graph_verify.stg_orders as ToB key (order_id)
    source key (order_id) references Orders (order_id)
    destination key (customer_id) references CustB (customer_id) no properties,
  dbt_graph_verify.stg_customers as AToX key (customer_id)
    source key (customer_id) references CustA (customer_id)
    destination key (customer_id) references X (customer_id) no properties
)
;

-- 同じラベル Entity を 2 つの node table で共有する（プロパティ名の集合が同じなら可）
create property graph if not exists dbt_graph_verify.lb_shared
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id)
    label Entity properties (order_id as id)
    label Sale properties (amount),
  dbt_graph_verify.stg_customers as Customer key (customer_id)
    label Entity properties (customer_id as id)
)
;
