mod common;
use bq_graph_check::check;

#[test]
fn graph_table_match_returns_same_schema_as_bigquery() {
    let v = check(&common::case_sql("match_ok"), &common::catalog_with_graph());
    common::assert_ok(&v);
    assert_eq!(v.schema.unwrap(), common::golden_schema("match_ok"));
}

#[test]
fn graph_table_unknown_property_is_rejected_at_same_location_as_bigquery() {
    let golden_err = common::golden("match_bad_prop").error.unwrap();
    let v = check(&common::case_sql("match_bad_prop"), &common::catalog_with_graph());
    common::assert_rejected(&v);
    let err = v.error.unwrap();
    assert!(err.contains("nameX"), "{err}");
    assert!(err.ends_with("at [5:12]") && golden_err.ends_with("at [5:12]"), "local: {err} / bigquery: {golden_err}");
}
