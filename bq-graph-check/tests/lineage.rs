//! graph をまたぐ column lineage（Fusion では graph の手前で切れていた部分）。
//! 期待値は cases/ddl_ok.sql の measure / property 定義から置いている（BigQuery には lineage の正解が無い）。
mod common;
use bq_graph_check::{lineage, LineageEdge};

fn edge(output: &str, via: &str, source: &str) -> LineageEdge {
    LineageEdge { output: output.into(), via: Some(via.into()), source: source.into() }
}

#[test]
fn graph_expand_measure_traces_back_to_element_table_column() {
    let mut edges = lineage(&common::case_sql("expand_ok"), &common::catalog_with_graph()).unwrap();
    edges.sort_by(|a, b| a.output.cmp(&b.output));
    assert_eq!(
        edges,
        vec![
            edge("customer_name", "dbt_graph_verify.shop_graph.Customer.customer_name", "dbt_graph_verify.stg_customers.customer_name"),
            edge("order_count", "dbt_graph_verify.shop_graph.Orders.order_count", "dbt_graph_verify.stg_orders.order_id"),
            edge("revenue", "dbt_graph_verify.shop_graph.Orders.total_amount", "dbt_graph_verify.stg_orders.amount"),
        ]
    );
}

// GRAPH_EXPAND はプロパティにない KEY 列も `<element>_<列>` として出す（golden `expand_node_key`）。
// その列はプロパティを経由せず element table の KEY 列そのものをたどる
#[test]
fn graph_expand_key_column_traces_back_to_element_table_key() {
    let sql = "select Customer_customer_id as id from graph_expand('dbt_graph_verify.lb_node_key')";
    let edges = lineage(sql, &common::catalog_with_setup_graphs()).unwrap();
    assert_eq!(
        edges,
        vec![edge("id", "dbt_graph_verify.lb_node_key.Customer.customer_id", "dbt_graph_verify.stg_customers.customer_id")]
    );
}
