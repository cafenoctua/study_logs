//! エラー出力（判定・文言・位置）が BigQuery の dry run の golden と完全一致すること。
mod common;
use bq_graph_check::check;

/// ddl_* は graph 未登録のカタログ、それ以外は ddl_ok の graph を登録したカタログで判定する
fn assert_matches_golden(case: &str) {
    let catalog = if case.starts_with("ddl_") { common::catalog() } else { common::catalog_with_graph() };
    let golden = common::golden(case);
    let v = check(&common::case_sql(case), &catalog);
    assert_eq!((v.ok, v.error.as_deref()), (golden.ok, golden.error.as_deref()), "case {case}: local vs BigQuery dry run");
}

#[test]
fn ddl_ok_matches_golden() {
    assert_matches_golden("ddl_ok");
}

#[test]
fn ddl_bad_measure_col_matches_golden() {
    assert_matches_golden("ddl_bad_measure_col");
}

#[test]
fn expand_ok_matches_golden() {
    assert_matches_golden("expand_ok");
}

#[test]
fn expand_bad_col_matches_golden() {
    assert_matches_golden("expand_bad_col");
}

#[test]
fn expand_measure_without_agg_matches_golden() {
    assert_matches_golden("expand_measure_without_agg");
}

#[test]
fn match_ok_matches_golden() {
    assert_matches_golden("match_ok");
}

#[test]
fn match_bad_prop_matches_golden() {
    assert_matches_golden("match_bad_prop");
}

/// project は任意。無くても graph は引ける（型表示に project が入らないだけ）
#[test]
fn catalog_without_project_still_resolves_graph() {
    let mut catalog = common::catalog();
    catalog.project = None;
    catalog.add_graph_ddl(&common::case_sql("ddl_ok")).expect("graph ddl registers");
    let v = check(&common::case_sql("match_ok"), &catalog);
    common::assert_ok(&v);
    assert_eq!(v.schema.unwrap(), common::golden_schema("match_ok"));
}
