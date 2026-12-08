//! バイナリを実際に起動し、cases/ に対する出力と exit code を検証する。
mod common;
use std::path::Path;
use std::process::{Command, Output};

fn run(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_bq-graph-check"))
        .current_dir(env!("CARGO_MANIFEST_DIR"))
        .args(args)
        .output()
        .expect("run bq-graph-check")
}

fn stdout(o: &Output) -> String {
    String::from_utf8(o.stdout.clone()).expect("utf-8 stdout")
}

fn check(files: &[&str]) -> Output {
    let mut args = vec!["check", "--catalog", "catalog.json"];
    args.extend_from_slice(files);
    run(&args)
}

/// エラー末尾 `at [L:C]` を (L, C) にする
fn parse_location(err: &str) -> (u64, u64) {
    let (_, pos) = err.rsplit_once("at [").expect("error has location");
    let (l, c) = pos.trim_end_matches(']').split_once(':').unwrap();
    (l.parse().unwrap(), c.parse().unwrap())
}

/// golden のエラー末尾 `at [L:C]` を (L, C) にする
fn golden_location(name: &str) -> (u64, u64) {
    parse_location(&common::golden(name).error.expect("golden error"))
}

#[test]
fn valid_files_exit_zero_with_no_diagnostics() {
    let o = check(&["cases/ddl_ok.sql", "cases/expand_ok.sql", "cases/match_ok.sql"]);
    assert_eq!(o.status.code(), Some(0), "stdout: {} stderr: {}", stdout(&o), String::from_utf8_lossy(&o.stderr));
    assert_eq!(stdout(&o), "");
}

#[test]
fn graph_ddl_is_registered_first_even_when_listed_last() {
    let o = check(&["cases/expand_ok.sql", "cases/match_ok.sql", "cases/ddl_ok.sql"]);
    assert_eq!(o.status.code(), Some(0), "stdout: {}", stdout(&o));
    assert_eq!(stdout(&o), "");
}

#[test]
fn query_error_is_reported_as_path_line_col_message_and_exits_one() {
    let (line, col) = golden_location("expand_bad_col");
    let o = check(&["cases/ddl_ok.sql", "cases/expand_bad_col.sql"]);
    assert_eq!(o.status.code(), Some(1));
    let out = stdout(&o);
    assert_eq!(out.lines().count(), 1, "only the failing file is reported: {out}");
    assert!(out.starts_with(&format!("cases/expand_bad_col.sql:{line}:{col}: ")), "{out}");
    assert!(out.trim_end().ends_with("Unrecognized name: Orders_total_amountX; Did you mean Orders_total_amount?"), "{out}");
}

#[test]
fn invalid_graph_ddl_is_reported_at_bigquery_location() {
    let (line, col) = golden_location("ddl_bad_measure_col");
    let o = check(&["cases/ddl_bad_measure_col.sql"]);
    assert_eq!(o.status.code(), Some(1));
    let out = stdout(&o);
    assert!(out.starts_with(&format!("cases/ddl_bad_measure_col.sql:{line}:{col}: ")), "{out}");
    assert!(out.contains("Unrecognized name: amountX"), "{out}");
}

#[test]
fn json_output_matches_bigquery_golden_for_every_case() {
    let mut names: Vec<String> = std::fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("cases"))
        .unwrap()
        .filter_map(|e| e.ok()?.path().file_name()?.to_str().map(str::to_string))
        .filter(|n| n.ends_with(".sql"))
        // 既知差分（README の表）と、検証用 graph（scripts/setup_bq.sql）が要る case は golden_cases.rs で照合する
        .filter(|n| !common::is_known_gap(n.trim_end_matches(".sql")))
        .filter(|n| !common::needs_setup_graphs(n.trim_end_matches(".sql")))
        .collect();
    names.sort();
    let paths: Vec<String> = names.iter().map(|n| format!("cases/{n}")).collect();
    let mut args = vec!["check", "--catalog", "catalog.json", "--format", "json"];
    args.extend(paths.iter().map(String::as_str));
    let o = run(&args);
    assert_eq!(o.status.code(), Some(1), "some cases are expected to fail");

    let report: serde_json::Value = serde_json::from_str(&stdout(&o)).expect("json output");
    assert_eq!(report["ok"], false);
    let files = report["files"].as_array().expect("files array");
    assert_eq!(files.len(), names.len());
    for (file, path) in files.iter().zip(&paths) {
        assert_eq!(file["path"], path.as_str());
        let name = path.trim_start_matches("cases/").trim_end_matches(".sql");
        let golden = common::golden(name);
        assert_eq!(file["ok"].as_bool(), Some(golden.ok), "{name}: {file}");
        if golden.ok {
            assert!(file["error"].is_null(), "{name}: {file}");
            let schema: Vec<(String, String)> = file["schema"]
                .as_array()
                .map(|cols| cols.iter().map(|c| (c["name"].as_str().unwrap().to_string(), c["type"].as_str().unwrap().to_string())).collect())
                .unwrap_or_default();
            let expected: Vec<(String, String)> = golden
                .schema
                .unwrap_or_default()
                .into_iter()
                .map(|c| (c.name, common::normalize_type(&c.ty)))
                .collect();
            assert_eq!(schema, expected, "{name}");
        } else {
            // BigQuery が位置を返さないエラー（存在しない graph など）は位置を照合しない
            if common::golden(name).error.as_deref().is_some_and(|e| e.contains("at [")) {
                let (line, col) = golden_location(name);
                assert_eq!(file["error"]["line"].as_u64(), Some(line), "{name}: {file}");
                assert_eq!(file["error"]["column"].as_u64(), Some(col), "{name}: {file}");
            }
            assert!(file["error"]["message"].as_str().is_some_and(|m| !m.contains("at [")), "{name}: {file}");
            assert!(file["schema"].is_null(), "{name}: {file}");
        }
    }
}

#[test]
fn json_output_marks_graph_ddl_files() {
    let o = run(&["check", "--catalog", "catalog.json", "--format", "json", "cases/expand_ok.sql", "cases/ddl_ok.sql"]);
    assert_eq!(o.status.code(), Some(0));
    let report: serde_json::Value = serde_json::from_str(&stdout(&o)).unwrap();
    assert_eq!(report["ok"], true);
    assert_eq!(report["files"][0]["kind"], "query");
    assert_eq!(report["files"][1]["kind"], "graph_ddl");
}

#[test]
fn unreadable_catalog_exits_two() {
    let o = run(&["check", "--catalog", "no_such_catalog.json", "cases/expand_ok.sql"]);
    assert_eq!(o.status.code(), Some(2));
}

#[test]
fn compare_subcommand_prints_table_agreeing_with_dry_run() {
    let o = run(&["compare"]);
    assert_eq!(o.status.code(), Some(0));
    let out = stdout(&o);
    assert!(out.contains("| case | local | BigQuery dry run | 判定一致 | 位置一致 | local 時間 |"), "{out}");
    for name in ["ddl_bad_measure_col", "ddl_ok", "expand_bad_col", "expand_measure_without_agg", "expand_ok", "match_bad_prop", "match_ok"] {
        assert!(out.contains(&format!("| {name} |")), "{name} missing: {out}");
    }
    // 判定（OK / NG）は、既知差分（README の表）を除いてすべて dry run と一致する
    for row in out.lines().filter(|l| l.starts_with("| ") && !l.starts_with("| case")) {
        let cells: Vec<&str> = row.split('|').map(str::trim).collect();
        let expected = if common::KNOWN_VERDICT_GAPS.contains(&cells[1]) { "❌" } else { "✅" };
        assert_eq!(cells[4], expected, "{row}");
    }
}

#[test]
fn graph_option_registers_ddl_before_checking_files() {
    let o = run(&["check", "--catalog", "catalog.json", "--graph", "cases/ddl_ok.sql", "cases/expand_ok.sql", "cases/match_ok.sql"]);
    assert_eq!(o.status.code(), Some(0), "stdout: {} stderr: {}", stdout(&o), String::from_utf8_lossy(&o.stderr));
    assert_eq!(stdout(&o), "");
}

#[test]
fn invalid_graph_option_ddl_is_reported_and_exits_one() {
    let (line, col) = golden_location("ddl_bad_measure_col");
    let o = run(&["check", "--catalog", "catalog.json", "--graph", "cases/ddl_bad_measure_col.sql", "cases/match_ok.sql"]);
    assert_eq!(o.status.code(), Some(1));
    assert!(stdout(&o).starts_with(&format!("cases/ddl_bad_measure_col.sql:{line}:{col}: ")), "{}", stdout(&o));
}

#[test]
fn query_mentioning_create_property_graph_in_comment_is_not_graph_ddl() {
    // コメントに DDL の文言があっても、文そのものがクエリならクエリとして判定する
    let dir = std::env::temp_dir().join(format!("bq-graph-check-cli-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("commented_query.sql");
    let sql = format!("-- ref: create property graph dbt_graph_verify.shop_graph\n{}", common::case_sql("expand_ok"));
    std::fs::write(&path, sql).unwrap();
    let o = run(&["check", "--catalog", "catalog.json", "--format", "json", "cases/ddl_ok.sql", path.to_str().unwrap()]);
    let report: serde_json::Value = serde_json::from_str(&stdout(&o)).unwrap();
    let kinds: Vec<&str> = report["files"].as_array().unwrap().iter().map(|f| f["kind"].as_str().unwrap()).collect();
    assert_eq!(kinds, ["graph_ddl", "query"], "{report}");
    assert_eq!(o.status.code(), Some(0), "{report}");
}

#[test]
fn catalog_option_accepts_bq_schema_cache_directory() {
    // `--catalog` にディレクトリを渡すと `bq show --schema` のキャッシュ（<dir>/<dataset>/<table>.json）として読む
    let o = run(&["check", "--catalog", "tests/fixtures/bq_schema", "cases/ddl_ok.sql", "cases/expand_ok.sql", "cases/match_ok.sql"]);
    assert_eq!(o.status.code(), Some(0), "{}{}", stdout(&o), String::from_utf8_lossy(&o.stderr));
}

#[test]
fn project_option_sets_project_for_bq_schema_cache() {
    // bq のスキーマには project が入らないので `--project` で渡す（GRAPH_NODE などの型表示に入る）
    let o = run(&[
        "check", "--catalog", "tests/fixtures/bq_schema", "--project", "example-project", "--format", "json",
        "cases/ddl_ok.sql", "cases/match_bad_prop.sql",
    ]);
    assert_eq!(o.status.code(), Some(1));
    let report: serde_json::Value = serde_json::from_str(&stdout(&o)).unwrap();
    let message = report["files"][1]["error"]["message"].as_str().unwrap();
    assert!(message.contains("GRAPH_NODE(`example-project`.dbt_graph_verify.shop_graph)"), "{message}");
}
