//! bq-graph-check の CLI。
//! - `check`: SQL ファイルをローカルで判定する（エラーがあれば exit 1、入力の読み込み失敗などは exit 2）
//! - `compare`: cases/*.sql の判定を BigQuery dry run の golden と並べた表を出す
mod cli;

use clap::{Parser, Subcommand};
use std::path::PathBuf;
use std::process::ExitCode;

#[derive(Parser)]
#[command(version, about = "BigQuery Graph / Measures をローカルで静的解析する")]
struct Args {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// SQL ファイルを判定する。`CREATE PROPERTY GRAPH` を含むファイルは先に graph として登録する
    Check {
        /// テーブル定義。JSON ファイル（dataset -> table -> columns）か、
        /// `bq show --schema` のキャッシュのディレクトリ（<dir>/<dataset>/<table>.json。scripts/fetch_schema.sh で作る）
        #[arg(long)]
        catalog: PathBuf,
        /// BigQuery の project ID（catalog の値を上書きする。キャッシュのディレクトリには project が入らないので必要なら指定）
        #[arg(long)]
        project: Option<String>,
        /// graph DDL として先に登録するファイル（内容による自動判別に加えて明示したいとき。繰り返し指定可）
        #[arg(long = "graph", value_name = "DDL")]
        graphs: Vec<PathBuf>,
        /// 出力形式
        #[arg(long, value_enum, default_value = "human")]
        format: cli::Format,
        /// 判定する SQL ファイル
        #[arg(required = true)]
        files: Vec<PathBuf>,
    },
    /// cases/*.sql の判定を BigQuery dry run の golden（cases/expected/）と並べて表示する
    Compare {
        /// テーブル定義（既定: このクレートの catalog.json）
        #[arg(long)]
        catalog: Option<PathBuf>,
        /// ケースのディレクトリ（既定: このクレートの cases/）
        #[arg(long)]
        cases: Option<PathBuf>,
    },
}

fn main() -> ExitCode {
    let result = match Args::parse().command {
        Command::Check { catalog, project, graphs, format, files } => (|| {
            let mut catalog = cli::load_catalog(&catalog).map_err(|e| anyhow::anyhow!("{}: {e:#}", catalog.display()))?;
            if project.is_some() {
                catalog.project = project;
            }
            let report = cli::run_check(catalog, &graphs, &files)?;
            print!("{}", cli::render(&report, format)?);
            Ok(if report.ok { ExitCode::SUCCESS } else { ExitCode::from(1) })
        })(),
        Command::Compare { catalog, cases } => {
            let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
            cli::run_compare(&catalog.unwrap_or_else(|| root.join("catalog.json")), &cases.unwrap_or_else(|| root.join("cases"))).map(|()| ExitCode::SUCCESS)
        }
    };
    result.unwrap_or_else(|e: anyhow::Error| {
        eprintln!("error: {e:#}");
        ExitCode::from(2)
    })
}
