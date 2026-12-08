//! GRAPH_EXPAND の入力制約（BigQuery ドキュメント記載）。期待値はドキュメントの仕様から置いている。
//!
//! 実 graph（scripts/setup_bq.sql）で dry run した golden との照合は tests/golden_cases.rs にある。
//! そこで分かった BigQuery との差（cafenoctua/notes#95）:
//! - TWO_ROOTS の DDL は BigQuery では無効（measure の式が列 amount を直接参照している）。
//!   amount をプロパティにした graph では、BigQuery も拒否するが文面は "at least one valid edge"
//! - IN_DEGREE_2 は BigQuery では root が 2 つのエラーが先に出る。root が 1 つなら入次数 2 は受け付けられる
//! - 非 measure 列への AGG は BigQuery も拒否するが、文面（No matching signature）と位置が違う
mod common;
use bq_graph_check::check;

fn catalog_with(ddl: &str) -> bq_graph_check::Catalog {
    let mut c = common::catalog();
    c.add_graph_ddl(ddl).expect("ddl registers");
    c
}

const TWO_ROOTS: &str = "create property graph dbt_graph_verify.g2
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id) properties (order_id, measure(sum(amount)) as total),
  dbt_graph_verify.stg_customers as Customer key (customer_id) properties (customer_id)
)";

const IN_DEGREE_2: &str = "create property graph dbt_graph_verify.g3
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
)";

#[test]
fn graph_expand_rejects_graph_with_two_root_nodes() {
    let v = check("select agg(Orders_total) as t from graph_expand('dbt_graph_verify.g2')", &catalog_with(TWO_ROOTS));
    common::assert_rejected(&v);
    assert!(v.error.unwrap().contains("exactly one root"));
}

#[test]
fn graph_expand_rejects_node_with_in_degree_two() {
    let v = check("select Customer_customer_id from graph_expand('dbt_graph_verify.g3')", &catalog_with(IN_DEGREE_2));
    common::assert_rejected(&v);
    assert!(v.error.unwrap().contains("in-degree at most 1"));
}

#[test]
fn agg_over_non_measure_column_is_rejected() {
    let v = check(
        "select agg(Orders_amount) as a from graph_expand('dbt_graph_verify.shop_graph')",
        &common::catalog_with_graph(),
    );
    common::assert_rejected(&v);
    assert!(v.error.unwrap().contains("AGG requires a MEASURE"));
}
