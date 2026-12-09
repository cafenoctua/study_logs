mod common;
use bq_graph_check::check;

#[test]
fn graph_expand_with_agg_returns_same_schema_as_bigquery() {
    let v = check(&common::case_sql("expand_ok"), &common::catalog_with_graph());
    common::assert_ok(&v);
    assert_eq!(v.schema.unwrap(), common::golden_schema("expand_ok"));
}

#[test]
fn graph_expand_unknown_column_is_rejected_at_same_location_as_bigquery() {
    let golden_err = common::golden("expand_bad_col").error.unwrap();
    let v = check(&common::case_sql("expand_bad_col"), &common::catalog_with_graph());
    common::assert_rejected(&v);
    let err = v.error.unwrap();
    assert!(err.contains("Orders_total_amountX"), "{err}");
    assert!(err.ends_with("at [3:7]") && golden_err.ends_with("at [3:7]"), "local: {err} / bigquery: {golden_err}");
}

#[test]
fn graph_expand_measure_without_agg_is_rejected_like_bigquery() {
    let golden_err = common::golden("expand_measure_without_agg").error.unwrap();
    let v = check(&common::case_sql("expand_measure_without_agg"), &common::catalog_with_graph());
    common::assert_rejected(&v);
    let err = v.error.unwrap();
    assert!(err.contains("MEASURE") && err.contains("AGG"), "local: {err} / bigquery: {golden_err}");
}
