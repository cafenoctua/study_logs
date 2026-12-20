mod common;
use bq_graph_check::{check, Column};

#[test]
fn plain_query_over_catalog_returns_output_schema() {
    let v = check("select order_id, amount from dbt_graph_verify.stg_orders", &common::catalog());
    common::assert_ok(&v);
    assert_eq!(
        v.schema.unwrap(),
        vec![
            Column { name: "order_id".into(), ty: "INT64".into() },
            Column { name: "amount".into(), ty: "NUMERIC".into() },
        ]
    );
}

#[test]
fn unknown_column_is_rejected_with_location() {
    let v = check("select amountX from dbt_graph_verify.stg_orders", &common::catalog());
    common::assert_rejected(&v);
    let err = v.error.unwrap();
    assert!(err.contains("amountX"), "error should name the column: {err}");
    assert!(err.contains("[1:8]"), "error should carry line:col like BigQuery: {err}");
}
