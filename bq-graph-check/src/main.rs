//! 薄い CLI: cases/*.sql をローカルで判定し、BigQuery dry run の golden と並べて表示する。
use bq_graph_check::{check, Catalog};
use std::path::Path;
use std::time::Instant;

fn main() -> anyhow::Result<()> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut catalog = Catalog::from_json_file(&root.join("catalog.json"))?;
    let t0 = Instant::now();
    catalog.add_graph_ddl(&std::fs::read_to_string(root.join("cases/ddl_ok.sql"))?)?;
    println!("graph 登録: {:?}\n", t0.elapsed());
    println!("| case | local | BigQuery dry run | 判定一致 | 位置一致 | local 時間 |");
    println!("|---|---|---|---|---|---|");
    let mut cases: Vec<_> = std::fs::read_dir(root.join("cases"))?.filter_map(Result::ok).map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "sql")).collect();
    cases.sort();
    for path in cases {
        let name = path.file_stem().unwrap().to_string_lossy().to_string();
        let sql = std::fs::read_to_string(&path)?;
        let t = Instant::now();
        let v = check(&sql, &catalog);
        let elapsed = t.elapsed();
        let golden: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(root.join(format!("cases/expected/{name}.json")))?)?;
        let g_ok = golden["ok"].as_bool().unwrap_or(false);
        let g_err = golden["error"].as_str().unwrap_or("");
        let local = if v.ok { "OK".to_string() } else { format!("NG: {}", v.error.clone().unwrap_or_default()) };
        let bq = if g_ok { "OK".to_string() } else { format!("NG: {g_err}") };
        let pos = |s: &str| s.rsplit_once("at [").map(|(_, p)| p.trim_end_matches(']').to_string());
        let same_pos = if v.ok && g_ok { "-".into() } else if pos(v.error.as_deref().unwrap_or("")) == pos(g_err) { "✅".to_string() } else { "❌".to_string() };
        println!("| {name} | {} | {} | {} | {same_pos} | {:.1?} |", local.replace('|', "\\|"), bq.replace('|', "\\|"), if v.ok == g_ok { "✅" } else { "❌" }, elapsed);
    }
    Ok(())
}
