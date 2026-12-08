//! カタログの入力形式: `bq show --schema --format=json` のキャッシュ（`<dir>/<dataset>/<table>.json`）。
use crate::{Catalog, Column};
use anyhow::Context;
use serde::Deserialize;
use std::path::Path;

/// `bq show --schema --format=json` の 1 フィールド
#[derive(Debug, Deserialize)]
struct BqField {
    name: String,
    #[serde(rename = "type")]
    ty: String,
    /// NULLABLE（省略時）/ REQUIRED / REPEATED
    #[serde(default)]
    mode: Option<String>,
    #[serde(default)]
    fields: Vec<BqField>,
    /// RANGE の要素型
    #[serde(default, rename = "rangeElementType")]
    range_element_type: Option<RangeElementType>,
}

#[derive(Debug, Deserialize)]
struct RangeElementType {
    #[serde(rename = "type")]
    ty: String,
}

/// `<dir>/<dataset>/<table>.json` を読み、dataset -> table -> columns のカタログを作る。
pub fn load_bq_schema_dir(dir: &Path) -> anyhow::Result<Catalog> {
    let mut catalog = Catalog::default();
    for dataset in std::fs::read_dir(dir).with_context(|| format!("read {}", dir.display()))? {
        let dataset = dataset?.path();
        if !dataset.is_dir() {
            continue;
        }
        let dataset_name = file_stem(&dataset)?;
        for table in std::fs::read_dir(&dataset)? {
            let table = table?.path();
            if table.extension().is_none_or(|x| x != "json") {
                continue;
            }
            let json = std::fs::read_to_string(&table)?;
            let columns = columns_from_bq_schema(&json).with_context(|| format!("parse {}", table.display()))?;
            catalog.datasets.entry(dataset_name.clone()).or_default().insert(file_stem(&table)?, columns);
        }
    }
    Ok(catalog)
}

/// `bq show --schema --format=json` の出力（フィールドの配列）を列定義に変換する。
pub fn columns_from_bq_schema(json: &str) -> anyhow::Result<Vec<Column>> {
    let fields: Vec<BqField> = serde_json::from_str(json)?;
    fields
        .iter()
        .map(|f| {
            let ty = type_name(f);
            // 解析時に panic させないよう、エンジンの型に変換できるかを読み込み時に確かめる
            crate::sql_type::parse(&ty).with_context(|| format!("column {}", f.name))?;
            Ok(Column { name: f.name.clone(), ty })
        })
        .collect()
}

/// フィールドの型を GoogleSQL の型の文字列表記にする（RECORD は STRUCT<...>、REPEATED は ARRAY<...>）
fn type_name(field: &BqField) -> String {
    let element = element_type_name(field);
    match field.mode.as_deref() {
        Some("REPEATED") => format!("ARRAY<{element}>"),
        _ => element,
    }
}

fn element_type_name(field: &BqField) -> String {
    match field.ty.as_str() {
        "RECORD" | "STRUCT" => {
            let fields: Vec<String> = field.fields.iter().map(|f| format!("{} {}", f.name, type_name(f))).collect();
            format!("STRUCT<{}>", fields.join(", "))
        }
        "RANGE" => match &field.range_element_type {
            Some(element) => format!("RANGE<{}>", scalar_type(&element.ty)),
            None => "RANGE".to_string(),
        },
        other => scalar_type(other).to_string(),
    }
}

/// BigQuery API の旧型名を GoogleSQL の型名にそろえる
fn scalar_type(ty: &str) -> &str {
    match ty {
        "INTEGER" => "INT64",
        "FLOAT" => "FLOAT64",
        "BOOLEAN" => "BOOL",
        other => other,
    }
}

fn file_stem(path: &Path) -> anyhow::Result<String> {
    Ok(path.file_stem().context("no file name")?.to_string_lossy().into_owned())
}
