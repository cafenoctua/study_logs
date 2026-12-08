mod common;
use bq_graph_check::catalog_input::load_bq_schema_dir;
use bq_graph_check::check;
use std::path::PathBuf;

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures").join(name)
}

#[test]
fn bq_schema_dir_loads_same_tables_as_catalog_json() {
    let loaded = load_bq_schema_dir(&fixture("bq_schema")).expect("load bq schema dir");
    assert_eq!(loaded.datasets, common::catalog().datasets);
}

fn nested_catalog() -> bq_graph_check::Catalog {
    load_bq_schema_dir(&fixture("bq_schema_nested")).expect("load nested bq schema dir")
}

fn output_types(sql: &str) -> Vec<String> {
    let v = check(sql, &nested_catalog());
    common::assert_ok(&v);
    v.schema.unwrap().into_iter().map(|c| c.ty).collect()
}

#[test]
fn record_column_fields_are_queryable() {
    assert_eq!(output_types("select user.id, user.name from shop.events"), ["INT64", "STRING"]);
}

#[test]
fn record_column_output_type_is_googlesql_struct() {
    assert_eq!(output_types("select user from shop.events"), ["STRUCT<id INT64, name STRING>"]);
}

#[test]
fn repeated_column_is_an_array() {
    assert_eq!(output_types("select tags from shop.events"), ["ARRAY<STRING>"]);
    assert_eq!(output_types("select t from shop.events, unnest(tags) t"), ["STRING"]);
}

#[test]
fn repeated_record_nested_in_repeated_record_is_unnestable() {
    assert_eq!(
        output_types("select i.sku, i.price, o.value from shop.events, unnest(items) i, unnest(i.options) o"),
        ["STRING", "NUMERIC", "STRING"]
    );
}

#[test]
fn range_column_uses_range_element_type() {
    assert_eq!(output_types("select active, range_start(active) from shop.events"), ["RANGE<DATE>", "DATE"]);
}

#[test]
fn other_bigquery_scalar_types_are_supported() {
    assert_eq!(
        output_types("select location, duration, at_time, flag, score from shop.events"),
        ["GEOGRAPHY", "INTERVAL", "TIME", "BOOL", "FLOAT64"]
    );
}

#[test]
fn unsupported_type_is_reported_at_load_time_with_file_name() {
    let err = load_bq_schema_dir(&fixture("bq_schema_invalid")).expect_err("unsupported type must fail to load");
    let msg = format!("{err:#}");
    assert!(msg.contains("bad_table.json"), "error should name the file: {msg}");
    assert!(msg.contains("NO_SUCH_TYPE"), "error should name the type: {msg}");
}

#[test]
fn graph_over_nested_columns_exposes_struct_and_array_properties() {
    let mut catalog = nested_catalog();
    catalog
        .add_graph_ddl(
            "create property graph shop.event_graph
             node tables (shop.events as Event key (event_id) properties (event_id, user, tags))",
        )
        .expect("graph over nested columns registers");
    let v = check(
        "select * from graph_table(shop.event_graph match (e:Event) return e.user.name as user_name, e.tags as tags)",
        &catalog,
    );
    common::assert_ok(&v);
    let types: Vec<String> = v.schema.unwrap().into_iter().map(|c| c.ty).collect();
    assert_eq!(types, ["STRING", "ARRAY<STRING>"]);
}

/// bq 形式のキャッシュから作ったカタログでも、全 case が dry run の golden と同じ判定になる。
/// `BQ_SCHEMA_DIR` を指定すると、scripts/fetch_schema.sh で取った実データのキャッシュで確かめられる。
#[test]
fn all_cases_match_golden_with_bq_schema_catalog() {
    let dir = std::env::var_os("BQ_SCHEMA_DIR").map_or_else(|| fixture("bq_schema"), PathBuf::from);
    let reference = common::catalog_with_setup_graphs();
    let mut catalog = load_bq_schema_dir(&dir).expect("load bq schema dir");
    // bq のスキーマには project が入らないので、比較対象の catalog.json と同じ project を持たせる
    catalog.project = reference.project.clone();
    catalog.add_graph_ddl(&common::case_sql("ddl_ok")).expect("graph ddl registers");
    let setup = std::fs::read_to_string(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("scripts/setup_bq.sql")).expect("setup_bq.sql");
    catalog.add_graph_ddl_script(&setup).expect("setup ddl registers");
    let cases_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("cases");
    let mut names: Vec<String> = std::fs::read_dir(cases_dir)
        .expect("cases dir")
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "sql"))
        .filter_map(|p| p.file_stem()?.to_str().map(str::to_string))
        .collect();
    names.sort();
    assert!(!names.is_empty());
    for name in &names {
        let sql = common::case_sql(name);
        let v = check(&sql, &catalog);
        if !common::KNOWN_VERDICT_GAPS.contains(&name.as_str()) {
            assert_eq!(v.ok, common::golden(name).ok, "{name}: {:?}", v.error);
        }
        assert_eq!(v, check(&sql, &reference), "{name}: differs from catalog.json");
    }
}
