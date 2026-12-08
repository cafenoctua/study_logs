//! cases/ の golden（BigQuery dry run）と、ローカル判定の照合（cafenoctua/notes#95）。
//! 正常・異常をペアにしている。BigQuery と食い違う case は `#[ignore]` に理由を書いて既知差分として残す。
mod common;
use bq_graph_check::{check, Catalog, Verdict};

fn run(name: &str, catalog: &Catalog) -> Verdict {
    check(&common::case_sql(name), catalog)
}

/// golden が OK でスキーマを持つ case: ローカルも OK で、同じスキーマを返す
fn assert_same_schema(name: &str, catalog: &Catalog) {
    let v = run(name, catalog);
    common::assert_ok(&v);
    assert_eq!(v.schema.unwrap(), common::golden_schema(name));
}

/// golden がエラーの case: ローカルも拒否し、メッセージに `needle` を含み、位置（あれば）が一致する
fn assert_rejected_like_bigquery(name: &str, catalog: &Catalog, needle: &str) {
    let golden = common::golden(name);
    assert!(!golden.ok, "golden of {name} should be an error");
    let golden_err = golden.error.unwrap();
    assert!(golden_err.contains(needle), "golden: {golden_err}");
    let v = run(name, catalog);
    common::assert_rejected(&v);
    let err = v.error.unwrap();
    assert!(err.contains(needle), "local: {err} / bigquery: {golden_err}");
    if let Some(loc) = common::error_location(&golden_err) {
        assert_eq!(common::error_location(&err), Some(loc), "local: {err} / bigquery: {golden_err}");
    }
}

/// 判定と位置は BigQuery と一致するが、メッセージの文面が違う case 用（文面の差は README の既知差分に記録）
fn assert_rejected_at_same_location(name: &str, catalog: &Catalog) {
    assert_rejected_like_bigquery(name, catalog, "");
}

/// 判定（拒否）だけを照合する case 用
fn assert_rejected_only(name: &str, catalog: &Catalog) {
    assert!(!common::golden(name).ok, "golden of {name} should be an error");
    common::assert_rejected(&run(name, catalog));
}

// --- GRAPH_TABLE: 多段パス ---

#[test]
fn match_multihop_returns_same_schema_as_bigquery() {
    assert_same_schema("match_multihop_ok", &common::catalog_with_graph());
}

#[test]
fn match_multihop_unknown_label_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("match_multihop_bad_label", &common::catalog_with_graph(), "Customr");
}

// --- GRAPH_TABLE: WHERE ---

#[test]
fn match_where_returns_same_schema_as_bigquery() {
    assert_same_schema("match_where_ok", &common::catalog_with_graph());
}

#[test]
fn match_where_type_mismatch_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("match_where_bad_type", &common::catalog_with_graph(), "STRING, INT64");
}

// --- GRAPH_TABLE / GRAPH_EXPAND: 存在しない graph（BigQuery は位置なしの Not found） ---

#[test]
fn match_unknown_graph_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("match_bad_graph", &common::catalog_with_graph(), "no_such_graph");
}

#[test]
fn expand_unknown_graph_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("expand_bad_graph", &common::catalog_with_graph(), "no_such_graph");
}

// --- GRAPH_EXPAND: 非 measure 列への AGG ---

#[test]
fn expand_agg_over_non_measure_is_rejected_like_bigquery() {
    assert_rejected_only("expand_agg_non_measure", &common::catalog_with_graph());
}

#[test]
#[ignore = "既知差分: BigQuery は AGG の呼び出し位置 [3:3]（No matching signature）、ローカルは引数の位置 [3:7] を返す"]
fn expand_agg_over_non_measure_is_rejected_at_same_location_as_bigquery() {
    assert_rejected_like_bigquery("expand_agg_non_measure", &common::catalog_with_graph(), "MEASURE");
}

// --- GRAPH_EXPAND: 入力制約（scripts/setup_bq.sql の graph） ---

// BigQuery: "Graph must have at least one valid edge if there are multiple node tables"
// ローカル: "requires exactly one root node"（判定と位置は一致、文面は既知差分）
#[test]
fn expand_graph_with_two_roots_and_no_edge_is_rejected_like_bigquery() {
    assert_rejected_at_same_location("expand_two_roots", &common::catalog_with_setup_graphs());
}

// BigQuery: root が 2 つ（start_node の指定を求める）を先に報告する
// ローカル: 入次数 2 を先に報告する（判定と位置は一致、文面は既知差分）
#[test]
fn expand_graph_with_two_roots_and_in_degree_two_is_rejected_like_bigquery() {
    assert_rejected_at_same_location("expand_in_degree2", &common::catalog_with_setup_graphs());
}

#[test]
#[ignore = "既知差分: BigQuery は root が 1 つなら入次数 2 の node も受け付け、edge 経由の列（AToHub_Hub_customer_id など）に展開する。ローカルは入次数 2 を拒否する"]
fn expand_graph_with_one_root_and_in_degree_two_returns_same_schema_as_bigquery() {
    assert_same_schema("expand_in_degree2_one_root", &common::catalog_with_setup_graphs());
}

// --- DDL: KEY ---

#[test]
fn ddl_without_key_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("ddl_missing_key", &common::catalog(), "key");
}

#[test]
fn ddl_with_unknown_key_column_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("ddl_bad_key_col", &common::catalog(), "customer_idX");
}

// --- DDL: measure の式が列を直接参照する ---

#[test]
#[ignore = "既知差分: BigQuery は measure の式がプロパティでない列を参照すると拒否する（Columns are not supported in graph measure property expressions）。ローカルは受け付ける"]
fn ddl_measure_over_non_property_column_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("ddl_measure_non_property", &common::catalog(), "measure");
}

/// golden がエラーの case: ローカルも拒否し、メッセージ（位置を含む）が BigQuery と完全に一致する
fn assert_rejected_same_as_bigquery(name: &str, catalog: &Catalog) {
    let golden = common::golden(name);
    assert!(!golden.ok, "golden of {name} should be an error");
    let v = run(name, catalog);
    common::assert_rejected(&v);
    assert_eq!(v.error.unwrap(), golden.error.unwrap(), "{name}");
}

// --- DDL: LABEL 句（cafenoctua/notes#97） ---

#[test]
fn ddl_shared_label_with_different_properties_is_rejected_like_bigquery() {
    assert_rejected_same_as_bigquery("ddl_label_props_mismatch", &common::catalog());
}

#[test]
fn ddl_property_with_conflicting_types_is_rejected_like_bigquery() {
    assert_rejected_same_as_bigquery("ddl_property_type_conflict", &common::catalog());
}

#[test]
fn ddl_property_defined_twice_in_element_is_rejected_like_bigquery() {
    assert_rejected_same_as_bigquery("ddl_property_multi_def", &common::catalog());
}

#[test]
fn ddl_duplicate_label_in_element_is_rejected_like_bigquery() {
    assert_rejected_same_as_bigquery("ddl_label_duplicate", &common::catalog());
}

#[test]
fn graphs_with_labels_and_edge_properties_register() {
    // scripts/setup_bq.sql の lb_* graph（複数ラベル・DEFAULT LABEL・共有ラベル・edge プロパティ）を登録できる
    common::catalog_with_setup_graphs();
}

// --- GRAPH_TABLE: ラベル指定（scripts/setup_bq.sql の lb_* graph） ---

#[test]
fn match_by_non_default_labels_with_edge_property_returns_same_schema_as_bigquery() {
    assert_same_schema("match_label_secondary", &common::catalog_with_setup_graphs());
}

// BigQuery: "Label Orders not found in property graph lb_shop"
// ローカル: "Label 'Orders' not found."（判定と位置は一致、文面は既知差分）
#[test]
fn match_by_alias_without_default_label_is_rejected_like_bigquery() {
    assert_rejected_like_bigquery("match_label_alias_not_label", &common::catalog_with_setup_graphs(), "Orders");
}

#[test]
#[ignore = "既知差分: 存在しないラベルの文面。BigQuery は `Label Orders not found in property graph lb_shop`、ローカル（GoogleSQL）は `Label 'Orders' not found.`"]
fn match_by_alias_without_default_label_is_rejected_with_same_message_as_bigquery() {
    assert_rejected_same_as_bigquery("match_label_alias_not_label", &common::catalog_with_setup_graphs());
}

#[test]
fn match_by_default_label_exposes_properties_of_all_labels_like_bigquery() {
    assert_same_schema("match_label_default", &common::catalog_with_setup_graphs());
}

#[test]
fn match_by_label_conjunction_returns_same_schema_as_bigquery() {
    assert_same_schema("match_label_and", &common::catalog_with_setup_graphs());
}

#[test]
fn match_by_label_disjunction_returns_same_schema_as_bigquery() {
    assert_same_schema("match_label_or", &common::catalog_with_setup_graphs());
}

#[test]
fn match_by_label_conjunction_matching_nothing_is_rejected_like_bigquery() {
    assert_rejected_same_as_bigquery("match_label_and_empty", &common::catalog_with_setup_graphs());
}

#[test]
fn match_unknown_property_lists_properties_of_all_labels_like_bigquery() {
    assert_rejected_same_as_bigquery("match_label_bad_prop", &common::catalog_with_setup_graphs());
}

#[test]
fn match_edge_without_label_returns_edge_properties_like_bigquery() {
    assert_same_schema("match_label_edge_any", &common::catalog_with_setup_graphs());
}

#[test]
fn match_by_label_shared_by_two_node_tables_returns_same_schema_as_bigquery() {
    assert_same_schema("match_label_shared", &common::catalog_with_setup_graphs());
}

#[test]
fn match_edge_properties_returns_same_schema_as_bigquery() {
    assert_same_schema("match_edge_props", &common::catalog_with_setup_graphs());
}

// --- GRAPH_EXPAND: ラベルと edge プロパティ ---

// default label 以外のラベルがあっても BigQuery は受け付け、element ごとに全ラベルのプロパティを
// `<element 別名>_<プロパティ>` に展開する（ラベル名は列名に出ない）
#[test]
fn expand_graph_with_multiple_labels_returns_same_schema_as_bigquery() {
    assert_same_schema("expand_multi_label", &common::catalog_with_setup_graphs());
}

#[test]
fn expand_graph_with_edge_properties_returns_same_schema_as_bigquery() {
    assert_same_schema("expand_edge_props", &common::catalog_with_setup_graphs());
}

#[test]
fn expand_edge_property_with_agg_returns_same_schema_as_bigquery() {
    assert_same_schema("expand_edge_props_agg", &common::catalog_with_setup_graphs());
}

#[test]
fn expand_appends_edge_key_columns_missing_from_properties_like_bigquery() {
    assert_same_schema("expand_edge_key", &common::catalog_with_setup_graphs());
}

#[test]
fn expand_appends_node_key_columns_missing_from_properties_like_bigquery() {
    assert_same_schema("expand_node_key", &common::catalog_with_setup_graphs());
}

#[test]
fn expand_orders_elements_breadth_first_like_bigquery() {
    assert_same_schema("expand_bfs_order", &common::catalog_with_setup_graphs());
}
