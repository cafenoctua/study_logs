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

/// LABEL 句のモデル化（scripts/setup_bq.sql の lb_shop）。期待値は DDL の記述から置いている
#[test]
fn labels_and_default_label_are_modeled_per_element() {
    let catalog = common::catalog_with_setup_graphs();
    let g = catalog.graphs.iter().find(|g| g.name == "lb_shop").expect("lb_shop");
    let labels = |alias: &str| -> Vec<(String, Vec<String>)> {
        let e = g.nodes.iter().chain(g.edges.iter().map(|e| &e.element)).find(|e| e.alias == alias).unwrap();
        e.labels.iter().map(|l| (l.name.clone(), l.properties.clone())).collect()
    };
    let s = |v: &[&str]| v.iter().map(|x| x.to_string()).collect::<Vec<_>>();
    assert_eq!(labels("Orders"), vec![("Sale".into(), s(&["order_id", "amount"])), ("Purchase".into(), s(&["order_id", "customer_id"]))]);
    // DEFAULT LABEL は element の別名のラベルになる
    assert_eq!(labels("Customer"), vec![("Customer".into(), s(&["customer_id", "customer_name"])), ("Person".into(), s(&["name"]))]);
    assert_eq!(labels("Placed"), vec![("PlacedBy".into(), s(&["paid", "order_id"]))]);
    // 複数ラベルで公開される同名プロパティは element のプロパティとしては 1 つ
    let orders = g.nodes.iter().find(|n| n.alias == "Orders").unwrap();
    assert_eq!(orders.properties.iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["order_id", "amount", "customer_id"]);
}
