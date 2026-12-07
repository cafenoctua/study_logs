use bq_graph_check::feature_selfcheck::{measure_ddl_feature, resolve_measure_ddl_feature, MEASURE_DDL_FEATURE_CANDIDATES};

#[test]
fn bundled_engine_resolves_measure_ddl_feature_from_default_candidates() {
    assert_eq!(resolve_measure_ddl_feature(MEASURE_DDL_FEATURE_CANDIDATES).unwrap(), 14126);
    assert_eq!(measure_ddl_feature().unwrap(), 14126);
}

#[test]
fn candidates_are_tried_in_order_until_measure_ddl_is_accepted() {
    // 14125 は上流 options.proto の値。同梱エンジンでは効かないので次の候補に進む
    assert_eq!(resolve_measure_ddl_feature(&[14125, 14126]).unwrap(), 14126);
}

#[test]
fn drifted_feature_id_fails_with_an_error_that_explains_the_cause() {
    let err = resolve_measure_ddl_feature(&[14125, 14100]).unwrap_err().to_string();
    assert!(err.contains("FEATURE_SQL_GRAPH_MEASURE_DDL"), "error should name the feature: {err}");
    assert!(err.contains("14125") && err.contains("14100"), "error should list the tried IDs: {err}");
    assert!(err.contains("MEASURE"), "error should carry the engine's own message: {err}");
    assert!(err.contains("README"), "error should point to the engine update procedure: {err}");
}
