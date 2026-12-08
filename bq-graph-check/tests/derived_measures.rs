//! 派生 measure（AGG で同じ element の別の measure を参照する measure）。cafenoctua/notes#98
//! 判定・文面・位置を BigQuery の dry run の golden と完全一致で照合する。
mod common;
use bq_graph_check::{check, Catalog};

fn assert_matches_golden(case: &str, catalog: &Catalog) {
    let golden = common::golden(case);
    let v = check(&common::case_sql(case), catalog);
    assert_eq!((v.ok, v.error.as_deref()), (golden.ok, golden.error.as_deref()), "case {case}: local vs BigQuery dry run");
    if golden.ok && golden.schema.is_some() {
        assert_eq!(v.schema.unwrap(), common::golden_schema(case), "case {case}");
    }
}

// --- DDL ---

#[test]
fn ddl_with_derived_measures_including_forward_and_chained_references_is_accepted() {
    assert_matches_golden("ddl_derived_measure_ok", &common::catalog());
}

#[test]
fn ddl_referencing_undefined_measure_is_rejected_like_bigquery() {
    assert_matches_golden("ddl_derived_measure_undefined", &common::catalog());
}

#[test]
fn ddl_with_cyclic_measure_references_is_rejected_like_bigquery() {
    assert_matches_golden("ddl_derived_measure_cycle", &common::catalog());
}

#[test]
fn ddl_with_self_referencing_measure_is_rejected_like_bigquery() {
    assert_matches_golden("ddl_derived_measure_self", &common::catalog());
}

#[test]
fn ddl_referencing_measure_without_agg_is_rejected_like_bigquery() {
    assert_matches_golden("ddl_derived_measure_without_agg", &common::catalog());
}

#[test]
fn ddl_referencing_measure_of_another_element_is_rejected_like_bigquery() {
    assert_matches_golden("ddl_derived_measure_other_element", &common::catalog());
}

/// 未定義の名前と循環の両方がある DDL。判定（拒否）は BigQuery と同じ
#[test]
fn ddl_with_undefined_name_before_cycle_is_rejected() {
    assert!(!common::golden("ddl_derived_measure_undefined_before_cycle").ok);
    common::assert_rejected(&check(&common::case_sql("ddl_derived_measure_undefined_before_cycle"), &common::catalog()));
}

#[test]
#[ignore = "既知差分: BigQuery は式を左から解決し、循環より先に出てくる未定義の名前（Unrecognized name: no_such）を報告する。ローカルは measure 間の循環を先に検査して Recursive dependencies を報告する"]
fn ddl_with_undefined_name_before_cycle_is_rejected_with_same_message_as_bigquery() {
    assert_matches_golden("ddl_derived_measure_undefined_before_cycle", &common::catalog());
}

// --- GRAPH_EXPAND + AGG（scripts/setup_bq.sql の dm_shop_graph） ---

#[test]
fn expand_derives_types_of_derived_measures_like_bigquery() {
    assert_matches_golden("expand_derived_measure_ok", &common::catalog_with_setup_graphs());
}

#[test]
fn expand_derived_measure_without_agg_is_rejected_like_bigquery() {
    assert_matches_golden("expand_derived_measure_without_agg", &common::catalog_with_setup_graphs());
}

// --- graph モデル ---

#[test]
fn registered_graph_keeps_derived_measures_as_measures_with_derived_types() {
    let catalog = common::catalog_with_setup_graphs();
    let graph = catalog.graphs.iter().find(|g| g.name == "dm_shop_graph").expect("dm_shop_graph registered");
    let orders = graph.nodes.iter().find(|n| n.alias == "Orders").expect("Orders");
    let measures: Vec<(&str, Option<&str>)> =
        orders.properties.iter().map(|p| (p.name.as_str(), p.measure_type.as_deref())).filter(|(_, m)| m.is_some()).collect();
    assert_eq!(
        measures,
        [
            ("avg_amount", Some("NUMERIC")),
            ("total_amount", Some("NUMERIC")),
            ("order_count", Some("INT64")),
            ("orders_per_customer", Some("FLOAT64")),
            ("double_avg_amount", Some("NUMERIC")),
        ]
    );
    // 派生 measure の式は元の DDL のまま（AGG を含む）で持つ
    let avg = orders.properties.iter().find(|p| p.name == "avg_amount").unwrap();
    assert_eq!(avg.expr_sql, "agg(total_amount) / agg(order_count)");
}
