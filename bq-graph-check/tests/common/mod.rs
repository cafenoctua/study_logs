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

pub fn golden(name: &str) -> Golden {
    let path = root().join("cases/expected").join(format!("{name}.json"));
    serde_json::from_str(&std::fs::read_to_string(path).expect("golden")).expect("golden json")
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
