//! GRAPH_EXPAND の入力制約。文面は scripts/setup_bq.sql の graph で取った dry run の golden
//! （expand_two_roots / expand_in_degree2 / expand_agg_non_measure、tests/golden_cases.rs で完全一致を照合）に合わせている。
//! ここではインラインの DDL（graph 名と位置が golden と違う）で、同じ規則が働くことを確かめる（cafenoctua/notes#140）。
mod common;
use bq_graph_check::check;

fn catalog_with(ddl: &str) -> bq_graph_check::Catalog {
    let mut c = common::catalog();
    c.add_graph_ddl(ddl).expect("ddl registers");
    c
}

const TWO_ROOTS: &str = "create property graph dbt_graph_verify.g2
node tables (
  dbt_graph_verify.stg_orders as Orders key (order_id) properties (order_id, amount, measure(sum(amount)) as total),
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
    assert!(v.error.unwrap().contains("Graph must have at least one valid edge if there are multiple node tables"));
}

#[test]
fn graph_expand_asks_for_start_node_when_graph_has_multiple_roots() {
    let v = check("select Customer_customer_id from graph_expand('dbt_graph_verify.g3')", &catalog_with(IN_DEGREE_2));
    common::assert_rejected(&v);
    assert!(v.error.unwrap().contains("Root node tables found: Orders, Orders2."));
}

#[test]
fn agg_over_non_measure_column_is_rejected() {
    let v = check(
        "select agg(Orders_amount) as a from graph_expand('dbt_graph_verify.shop_graph')",
        &common::catalog_with_graph(),
    );
    common::assert_rejected(&v);
    assert_eq!(
        v.error.unwrap(),
        "No matching signature for aggregate function AGG Argument types: NUMERIC Signature: AGG(MEASURE<T1>) Argument 1: expected MEASURE<T1>, found NUMERIC at [1:8]"
    );
}

#[test]
fn measure_over_column_that_is_not_a_property_is_rejected() {
    // amount はプロパティでないので、measure の式から参照できない
    let ddl = TWO_ROOTS.replace("order_id, amount, measure", "order_id, measure");
    let v = check(&ddl, &common::catalog());
    assert_eq!(v.error.as_deref(), Some("Columns are not supported in graph measure property expressions at [3:90]"));
}
