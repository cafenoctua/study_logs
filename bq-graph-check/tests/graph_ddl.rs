mod common;
use bq_graph_check::check;

#[test]
fn ddl_with_measures_is_accepted_like_bigquery() {
    assert!(common::golden("ddl_ok").ok);
    let v = check(&common::case_sql("ddl_ok"), &common::catalog());
    common::assert_ok(&v);
    assert_eq!(v.schema, None, "DDL produces no output schema");
}

#[test]
fn ddl_with_unknown_column_in_measure_is_rejected_at_same_location_as_bigquery() {
    let golden_err = common::golden("ddl_bad_measure_col").error.unwrap();
    let v = check(&common::case_sql("ddl_bad_measure_col"), &common::catalog());
    common::assert_rejected(&v);
    let err = v.error.unwrap();
    assert!(err.contains("amountX"), "{err}");
    assert!(err.ends_with("at [7:19]") && golden_err.ends_with("at [7:19]"), "local: {err} / bigquery: {golden_err}");
}
