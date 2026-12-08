//! CLI のサブコマンド本体（引数解析は main.rs）。
use bq_graph_check::{check, Catalog, Verdict};
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::time::Instant;

#[derive(Debug, Clone, Copy, PartialEq, Eq, clap::ValueEnum)]
pub enum Format {
    /// `path:line:col: message`（エラーのあるファイルだけ）
    Human,
    /// ファイルごとの判定・エラー・位置・出力スキーマ
    Json,
}

#[derive(Debug, Serialize)]
pub struct Report {
    pub ok: bool,
    pub files: Vec<FileReport>,
}

#[derive(Debug, Serialize)]
pub struct FileReport {
    pub path: String,
    pub kind: Kind,
    pub ok: bool,
    pub error: Option<Diagnostic>,
    pub schema: Option<Vec<SchemaColumn>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    GraphDdl,
    Query,
}

#[derive(Debug, Serialize)]
pub struct Diagnostic {
    pub message: String,
    pub line: Option<u32>,
    pub column: Option<u32>,
}

#[derive(Debug, Serialize)]
pub struct SchemaColumn {
    pub name: String,
    #[serde(rename = "type")]
    pub ty: String,
}

impl Diagnostic {
    /// BigQuery 形式の `... at [L:C]` を本文と位置に分ける
    fn from_message(message: &str) -> Self {
        let located = message.strip_suffix(']').and_then(|m| m.rsplit_once(" at [")).and_then(|(head, pos)| {
            let (l, c) = pos.split_once(':')?;
            Some((head, l.parse().ok()?, c.parse().ok()?))
        });
        match located {
            Some((head, line, column)) => Self { message: head.to_string(), line: Some(line), column: Some(column) },
            None => Self { message: message.to_string(), line: None, column: None },
        }
    }
}

fn file_report(path: &Path, kind: Kind, verdict: Verdict) -> FileReport {
    FileReport {
        path: path.display().to_string(),
        kind,
        ok: verdict.ok,
        error: verdict.error.as_deref().map(Diagnostic::from_message),
        schema: verdict.schema.map(|cols| cols.into_iter().map(|c| SchemaColumn { name: c.name, ty: c.ty }).collect()),
    }
}

/// `--catalog` を読む。ディレクトリなら `bq show --schema` のキャッシュ、ファイルなら catalog.json 形式。
pub fn load_catalog(path: &Path) -> anyhow::Result<Catalog> {
    if path.is_dir() { bq_graph_check::catalog_input::load_bq_schema_dir(path) } else { Catalog::from_json_file(path) }
}

/// graph DDL（`graphs` と、`files` のうち構文木が `CREATE PROPERTY GRAPH` 文のもの）を先に登録してから、
/// 残りのファイルを判定する。結果は `graphs`、`files` の順に引数どおり並べる。
pub fn run_check(mut catalog: Catalog, graphs: &[PathBuf], files: &[PathBuf]) -> anyhow::Result<Report> {
    let inputs = graphs
        .iter()
        .map(|p| (p, true))
        .chain(files.iter().map(|p| (p, false)))
        .map(|(p, forced)| {
            let sql = std::fs::read_to_string(p).map_err(|e| anyhow::anyhow!("{}: {e}", p.display()))?;
            let kind = if forced || bq_graph_check::is_graph_ddl(&sql) { Kind::GraphDdl } else { Kind::Query };
            Ok((p, kind, sql))
        })
        .collect::<anyhow::Result<Vec<_>>>()?;
    let mut results: Vec<Option<FileReport>> = inputs.iter().map(|_| None).collect();
    for (i, (path, kind, sql)) in inputs.iter().enumerate().filter(|(_, (_, kind, _))| *kind == Kind::GraphDdl) {
        let mut verdict = check(sql, &catalog);
        if verdict.ok
            && let Err(e) = catalog.add_graph_ddl(sql)
        {
            verdict = Verdict { ok: false, error: Some(e.to_string()), schema: None };
        }
        results[i] = Some(file_report(path, *kind, verdict));
    }
    for (i, (path, kind, sql)) in inputs.iter().enumerate().filter(|(_, (_, kind, _))| *kind == Kind::Query) {
        results[i] = Some(file_report(path, *kind, check(sql, &catalog)));
    }
    let files: Vec<FileReport> = results.into_iter().map(|r| r.expect("every file is checked")).collect();
    Ok(Report { ok: files.iter().all(|f| f.ok), files })
}

pub fn render(report: &Report, format: Format) -> anyhow::Result<String> {
    Ok(match format {
        Format::Json => serde_json::to_string_pretty(report)? + "\n",
        Format::Human => report
            .files
            .iter()
            .filter_map(|f| {
                let e = f.error.as_ref()?;
                Some(match (e.line, e.column) {
                    (Some(l), Some(c)) => format!("{}:{l}:{c}: {}\n", f.path, e.message),
                    _ => format!("{}: {}\n", f.path, e.message),
                })
            })
            .collect(),
    })
}

/// cases/*.sql をローカルで判定し、BigQuery dry run の golden（cases/expected/）と並べた表を出す。
pub fn run_compare(catalog_path: &Path, cases_dir: &Path) -> anyhow::Result<()> {
    let mut catalog = Catalog::from_json_file(catalog_path)?;
    let t0 = Instant::now();
    catalog.add_graph_ddl(&std::fs::read_to_string(cases_dir.join("ddl_ok.sql"))?)?;
    // GRAPH_EXPAND の入力制約の case 用の検証用 graph（cases/ の隣の scripts/setup_bq.sql）があれば登録する
    if let Some(setup) = cases_dir.parent().map(|d| d.join("scripts/setup_bq.sql")).filter(|p| p.exists()) {
        catalog.add_graph_ddl_script(&std::fs::read_to_string(setup)?)?;
    }
    println!("graph 登録: {:?}\n", t0.elapsed());
    println!("| case | local | BigQuery dry run | 判定一致 | 位置一致 | local 時間 |");
    println!("|---|---|---|---|---|---|");
    let mut cases: Vec<_> = std::fs::read_dir(cases_dir)?.filter_map(Result::ok).map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "sql")).collect();
    cases.sort();
    for path in cases {
        let name = path.file_stem().unwrap().to_string_lossy().to_string();
        let sql = std::fs::read_to_string(&path)?;
        let t = Instant::now();
        let v = check(&sql, &catalog);
        let elapsed = t.elapsed();
        let golden: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(cases_dir.join(format!("expected/{name}.json")))?)?;
        let g_ok = golden["ok"].as_bool().unwrap_or(false);
        let g_err = catalog.localize_golden(golden["error"].as_str().unwrap_or(""));
        let g_err = g_err.as_str();
        // 複数行のエラー（GoogleSQL の signature 候補など）は、golden と同じく空白でつないで 1 行にする
        let local = if v.ok { "OK".to_string() } else { format!("NG: {}", v.error.clone().unwrap_or_default().split_whitespace().collect::<Vec<_>>().join(" ")) };
        let bq = if g_ok { "OK".to_string() } else { format!("NG: {g_err}") };
        let pos = |s: &str| s.rsplit_once("at [").map(|(_, p)| p.trim_end_matches(']').to_string());
        let same_pos = if v.ok && g_ok { "-".into() } else if pos(v.error.as_deref().unwrap_or("")) == pos(g_err) { "✅".to_string() } else { "❌".to_string() };
        println!("| {name} | {} | {} | {} | {same_pos} | {:.1?} |", local.replace('|', "\\|"), bq.replace('|', "\\|"), if v.ok == g_ok { "✅" } else { "❌" }, elapsed);
    }
    Ok(())
}
