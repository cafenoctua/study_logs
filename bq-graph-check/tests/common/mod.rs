#![allow(dead_code)]
use bq_graph_check::{Catalog, Column, Verdict};
use serde::Deserialize;
use std::path::PathBuf;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

pub fn catalog() -> Catalog {
    Catalog::from_json_file(&root().join("catalog.json")).expect("catalog.json")
}

pub fn case_sql(name: &str) -> String {
    std::fs::read_to_string(root().join("cases").join(format!("{name}.sql"))).expect("case sql")
}

/// BigQuery の dry run 結果（scripts/dryrun.sh が作る golden）
#[derive(Debug, Deserialize)]
pub struct Golden {
    pub ok: bool,
    pub error: Option<String>,
    pub schema: Option<Vec<GoldenColumn>>,
}

#[derive(Debug, Deserialize)]
pub struct GoldenColumn {
    pub name: String,
    #[serde(rename = "type")]
    pub ty: String,
}

/// golden を読む。エラー文中の `<project>`（dryrun.sh が置き換えたもの）は catalog.json の project に戻す
pub fn golden(name: &str) -> Golden {
    let path = root().join("cases/expected").join(format!("{name}.json"));
    let mut g: Golden = serde_json::from_str(&std::fs::read_to_string(path).expect("golden")).expect("golden json");
    let catalog = catalog();
    g.error = g.error.map(|e| catalog.localize_golden(&e));
    g
}

/// 判定（OK / NG）が BigQuery と食い違う既知差分（tests/golden_cases.rs で `#[ignore]`、README の既知差分の表）
pub const KNOWN_VERDICT_GAPS: &[&str] = &["ddl_measure_non_property", "expand_in_degree2_one_root"];
/// 判定は合うが、文面か位置が BigQuery と違う既知差分
pub const KNOWN_MESSAGE_GAPS: &[&str] = &[
    "expand_agg_non_measure",
    "expand_two_roots",
    "expand_in_degree2",
    "match_multihop_bad_label",
    "match_label_alias_not_label",
];

pub fn is_known_gap(name: &str) -> bool {
    KNOWN_VERDICT_GAPS.contains(&name) || KNOWN_MESSAGE_GAPS.contains(&name)
}

/// BigQuery API の旧型名を GoogleSQL の型名にそろえる
pub fn normalize_type(ty: &str) -> String {
    match ty {
        "INTEGER" => "INT64",
        "FLOAT" => "FLOAT64",
        "BOOLEAN" => "BOOL",
        other => other,
    }
    .to_string()
}

pub fn golden_schema(name: &str) -> Vec<Column> {
    golden(name)
        .schema
        .expect("golden has schema")
        .into_iter()
        .map(|c| Column { name: c.name, ty: normalize_type(&c.ty) })
        .collect()
}

pub fn assert_ok(v: &Verdict) {
    assert!(v.ok, "expected OK but got error: {:?}", v.error);
}

pub fn assert_rejected(v: &Verdict) {
    assert!(!v.ok, "expected rejection but analysis succeeded (schema: {:?})", v.schema);
}

/// stg_* に加え、cases/ddl_ok.sql の property graph を登録したカタログ
pub fn catalog_with_graph() -> Catalog {
    let mut c = catalog();
    c.add_graph_ddl(&case_sql("ddl_ok")).expect("graph ddl registers");
    c
}

/// stg_* に加え、cases/ddl_ok.sql の graph と scripts/setup_bq.sql の検証用 graph（ge_*）を登録したカタログ
pub fn catalog_with_setup_graphs() -> Catalog {
    let mut c = catalog_with_graph();
    c.add_graph_ddl_script(&setup_script()).unwrap_or_else(|e| panic!("setup ddl registers: {e}"));
    c
}

/// scripts/setup_bq.sql の DDL
pub fn setup_script() -> String {
    std::fs::read_to_string(root().join("scripts/setup_bq.sql")).expect("setup_bq.sql")
}

/// case の SQL が scripts/setup_bq.sql で作る検証用 graph（ge_* / lb_*）を参照するか
pub fn uses_setup_graphs(name: &str) -> bool {
    let sql = case_sql(name);
    setup_script()
        .lines()
        .filter_map(|l| l.trim().strip_prefix("create property graph if not exists "))
        .any(|graph| sql.contains(graph.trim()))
}

/// golden のエラー位置（末尾の `at [行:列]`）
pub fn error_location(err: &str) -> Option<&str> {
    err.rsplit_once(" at [").map(|(_, p)| p.trim_end_matches(']'))
}
