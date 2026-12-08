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

/// golden がエラーの case: ローカルも拒否し、文面と位置が BigQuery と完全に一致する
fn assert_same_error_as_bigquery(name: &str, catalog: &Catalog) {
    let golden = common::golden(name);
    assert!(!golden.ok, "golden of {name} should be an error");
    let v = run(name, catalog);
    assert_eq!(v.error, golden.error, "{name}: local vs BigQuery dry run");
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

// --- GRAPH_EXPAND: 非 measure 列への AGG（cafenoctua/notes#140） ---

#[test]
fn expand_agg_over_non_measure_is_rejected_like_bigquery() {
    assert_same_error_as_bigquery("expand_agg_non_measure", &common::catalog_with_graph());
}

// --- GRAPH_EXPAND: 入力制約（scripts/setup_bq.sql の graph、cafenoctua/notes#140） ---

#[test]
fn expand_graph_with_two_roots_and_no_edge_is_rejected_like_bigquery() {
    assert_same_error_as_bigquery("expand_two_roots", &common::catalog_with_setup_graphs());
}

// root が 2 つ（start_node の指定を求める）を、入次数 2 より先に報告する
#[test]
fn expand_graph_with_two_roots_and_in_degree_two_is_rejected_like_bigquery() {
    assert_same_error_as_bigquery("expand_in_degree2", &common::catalog_with_setup_graphs());
}

// root 名は宣言順ではなく名前順に並ぶ
#[test]
fn expand_graph_with_multiple_roots_lists_roots_sorted_like_bigquery() {
    assert_same_error_as_bigquery("expand_roots_sorted", &common::catalog_with_setup_graphs());
}

// --- GRAPH_EXPAND: 展開列の並びと命名（scripts/setup_bq.sql の graph、cafenoctua/notes#140） ---

// node 内のプロパティは名前のバイト順
#[test]
fn expand_select_star_orders_properties_by_name_like_bigquery() {
    assert_same_schema("expand_star_sorted", &common::catalog_with_graph());
}

// node は root からの幅優先（同じ深さは edge の宣言順）
#[test]
fn expand_select_star_orders_nodes_breadth_first_like_bigquery() {
    assert_same_schema("expand_bfs_order", &common::catalog_with_setup_graphs());
}

// root が 1 つなら入次数 2 の node も受け付け、経路ごとに edge 名を前に付けた列（AToHub_Hub_customer_id）へ展開する
#[test]
fn expand_graph_with_one_root_and_in_degree_two_returns_same_schema_as_bigquery() {
    assert_same_schema("expand_in_degree2_one_root", &common::catalog_with_setup_graphs());
}

// 入次数 2 の node の子孫も経路ごとに展開される（AToH_H_HToT_T_customer_id）
#[test]
fn expand_descendants_of_in_degree_two_node_are_prefixed_by_path_like_bigquery() {
    assert_same_schema("expand_diamond_tail", &common::catalog_with_setup_graphs());
}

// プロパティに無い key 列は、プロパティのあとに出る
#[test]
fn expand_appends_key_columns_missing_from_properties_like_bigquery() {
    assert_same_schema("expand_key_columns", &common::catalog_with_setup_graphs());
}

// edge が参照するだけの列（key でない）は出ない
#[test]
fn expand_does_not_output_edge_reference_columns_like_bigquery() {
    assert_same_schema("expand_key_not_ref", &common::catalog_with_setup_graphs());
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

// --- DDL: measure の式が参照できるのはプロパティだけ（cafenoctua/notes#140） ---

#[test]
fn ddl_measure_over_non_property_column_is_rejected_like_bigquery() {
    assert_same_error_as_bigquery("ddl_measure_non_property", &common::catalog());
}

// プロパティの別名（amount as amt の amt）なら measure の式から参照できる
#[test]
fn ddl_measure_over_property_alias_is_accepted_like_bigquery() {
    assert!(common::golden("ddl_measure_alias_property").ok);
    common::assert_ok(&run("ddl_measure_alias_property", &common::catalog()));
}

#[test]
#[ignore = "既知差分: DDL の判定は BigQuery と同じく OK だが、measure の型を element table の列で付けるため、別名 amt を参照する measure の graph を登録できない"]
fn ddl_measure_over_property_alias_can_be_registered() {
    let mut catalog = common::catalog();
    catalog.add_graph_ddl(&common::case_sql("ddl_measure_alias_property")).expect("BigQuery accepts this DDL");
}
