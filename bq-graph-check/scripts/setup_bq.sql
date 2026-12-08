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

-- ここから cafenoctua/notes#140: GRAPH_EXPAND の展開規則（列の並び・命名・key 列）を dry run で確かめるための graph（ge2_*）

-- 列の並び: node は root からの幅優先（同じ深さは edge の宣言順）、node 内のプロパティは名前のバイト順（大文字が先）
create property graph if not exists dbt_graph_verify.ge2_order
node tables (
  dbt_graph_verify.stg_orders as Root key (order_id) properties (order_id, customer_id as B_upper, amount as a_lower),
  dbt_graph_verify.stg_customers as Leaf key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_customers as Xa key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_customers as Yb key (customer_id) properties (customer_id)
)
edge tables (
  dbt_graph_verify.stg_orders as RootToYb key (order_id)
    source key (order_id) references Root (order_id)
    destination key (customer_id) references Yb (customer_id) no properties,
  dbt_graph_verify.stg_customers as YbToLeaf key (customer_id)
    source key (customer_id) references Yb (customer_id)
    destination key (customer_id) references Leaf (customer_id) no properties,
  dbt_graph_verify.stg_orders as RootToXa key (order_id)
    source key (order_id) references Root (order_id)
    destination key (customer_id) references Xa (customer_id) no properties
);

-- 入次数 2 の H は経路ごとに展開され、列名は edge 名つき（AToH_H_*, CToH_H_*）。H の子 T も経路ごとに AToH_H_HToT_T_* になる
create property graph if not exists dbt_graph_verify.ge2_diamond_tail
node tables (
  dbt_graph_verify.stg_orders as R key (order_id) properties (order_id),
  dbt_graph_verify.stg_customers as A key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_customers as B key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_customers as C key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_customers as H key (customer_id) properties (customer_id, customer_name),
  dbt_graph_verify.stg_customers as T key (customer_id) properties (customer_id)
)
edge tables (
  dbt_graph_verify.stg_orders as RToA key (order_id)
    source key (order_id) references R (order_id)
    destination key (customer_id) references A (customer_id) no properties,
  dbt_graph_verify.stg_orders as RToB key (order_id)
    source key (order_id) references R (order_id)
    destination key (customer_id) references B (customer_id) no properties,
  dbt_graph_verify.stg_customers as BToC key (customer_id)
    source key (customer_id) references B (customer_id)
    destination key (customer_id) references C (customer_id) no properties,
  dbt_graph_verify.stg_customers as AToH key (customer_id)
    source key (customer_id) references A (customer_id)
    destination key (customer_id) references H (customer_id) no properties,
  dbt_graph_verify.stg_customers as CToH key (customer_id)
    source key (customer_id) references C (customer_id)
    destination key (customer_id) references H (customer_id) no properties,
  dbt_graph_verify.stg_customers as HToT key (customer_id)
    source key (customer_id) references H (customer_id)
    destination key (customer_id) references T (customer_id) no properties
);

-- プロパティに含まれない key 列は、プロパティ（バイト順）のあとに <node>_<key> として出る
create property graph if not exists dbt_graph_verify.ge2_hidden_key
node tables (
  dbt_graph_verify.stg_orders as Ord key (order_id) properties (customer_id as z_cust),
  dbt_graph_verify.stg_customers as Cust key (customer_id) properties (customer_name as z_name)
)
edge tables (
  dbt_graph_verify.stg_orders as OrdToCust key (order_id)
    source key (order_id) references Ord (order_id)
    destination key (customer_id) references Cust (customer_id) no properties
);

-- edge が参照する node の列（customer_id）は key でなければ出ない（出るのは key の order_id）
create property graph if not exists dbt_graph_verify.ge2_hidden_ref
node tables (
  dbt_graph_verify.stg_orders as Ord key (order_id) properties (amount as z_amt),
  dbt_graph_verify.stg_customers as Cust key (customer_id) properties (customer_name as z_name)
)
edge tables (
  dbt_graph_verify.stg_orders as OrdToCust key (order_id)
    source key (customer_id) references Ord (customer_id)
    destination key (customer_id) references Cust (customer_id) no properties
);

-- root が複数のエラーで、root 名は宣言順（Zr, Ar）ではなく名前順（Ar, Zr）で並ぶ
create property graph if not exists dbt_graph_verify.ge2_roots_order
node tables (
  dbt_graph_verify.stg_orders as Zr key (order_id) properties (order_id),
  dbt_graph_verify.stg_customers as Mid key (customer_id) properties (customer_id),
  dbt_graph_verify.stg_orders as Ar key (order_id) properties (order_id)
)
edge tables (
  dbt_graph_verify.stg_orders as ZrToMid key (order_id)
    source key (order_id) references Zr (order_id)
    destination key (customer_id) references Mid (customer_id) no properties,
  dbt_graph_verify.stg_orders as ArToMid key (order_id)
    source key (order_id) references Ar (order_id)
    destination key (customer_id) references Mid (customer_id) no properties
);
