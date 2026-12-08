//! BigQuery Graph / Measures をローカルで静的解析するスパイク。
pub mod catalog_input;
pub mod derived_measure;
pub mod feature_selfcheck;
pub mod graph_expand;
pub mod graph_model;
pub mod sql_type;

use graph_model::GraphModel;
use serde::Deserialize;
use std::collections::BTreeMap;
use std::path::Path;

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Column {
    pub name: String,
    #[serde(rename = "type")]
    pub ty: String,
}

/// dataset -> table -> columns
#[derive(Debug, Clone, Default, Deserialize)]
pub struct Catalog {
    /// BigQuery の project ID（任意）。指定すると `project.dataset.table` でも引け、
    /// GRAPH_NODE などの型表示に BigQuery と同じく project 名が入る。
    #[serde(default)]
    pub project: Option<String>,
    #[serde(flatten)]
    pub datasets: BTreeMap<String, BTreeMap<String, Vec<Column>>>,
    /// add_graph_ddl で登録した property graph
    #[serde(skip)]
    pub graphs: Vec<GraphModel>,
}

impl Catalog {
    /// テーブル定義を読み込む。起動時の自己診断も兼ね、エンジンで measure DDL を有効化できなければ止める。
    pub fn from_json_file(path: &Path) -> anyhow::Result<Self> {
        feature_selfcheck::measure_ddl_feature()?;
        Ok(serde_json::from_str(&std::fs::read_to_string(path)?)?)
    }

    /// `CREATE PROPERTY GRAPH` 文を解析し、graph をカタログに登録する。
    pub fn add_graph_ddl(&mut self, ddl: &str) -> anyhow::Result<()> {
        let verdict = check(ddl, self);
        anyhow::ensure!(verdict.ok, "graph DDL is invalid: {}", verdict.error.unwrap_or_default());
        let mut module = new_module()?;
        let parsed = module.parse_statement(ddl)?;
        // プロパティ式の型 = element table に対する `SELECT <式>` の出力型（集計式もそのまま型付けできる）
        let type_of = |dataset: &str, table: &str, expr: &str| -> anyhow::Result<String> {
            let v = check(&format!("select {expr} from {dataset}.{table}"), self);
            match v.schema.and_then(|s| s.into_iter().next()) {
                Some(col) if v.ok => Ok(col.ty),
                _ => anyhow::bail!(v.error.unwrap_or_else(|| "no output column".into())),
            }
        };
        // 派生 measure（AGG で別の measure を参照する）の式はそのままでは型付けできないので、依存順に導出した型を使う
        let derived = prepare_derived_measures(ddl, parsed.root(), self)
            .map_err(|e| anyhow::anyhow!("{} at {}", e.message, graph_expand::location(ddl, e.offset)))?;
        let measure_types = derived.map(|d| d.measure_types).unwrap_or_default();
        let type_of = |dataset: &str, table: &str, expr: &str| -> anyhow::Result<String> {
            match measure_types.iter().find(|m| m.dataset == dataset && m.table == table && m.expr_sql == expr) {
                Some(m) => Ok(m.ty.clone()),
                None => type_of(dataset, table, expr),
            }
        };
        let mut model = graph_model::from_ddl(ddl, parsed.root(), &type_of)?;
        // 同じ table・同じ式の派生 measure が複数の element にあっても、element と名前で型を確定させる
        for element in model.nodes.iter_mut().chain(model.edges.iter_mut().map(|e| &mut e.element)) {
            for p in element.properties.iter_mut().filter(|p| p.measure_type.is_some()) {
                if let Some(m) = measure_types.iter().find(|m| m.element == element.alias && m.name == p.name) {
                    p.ty = m.ty.clone();
                    p.measure_type = Some(m.ty.clone());
                }
            }
        }
        self.graphs.retain(|g| !(g.dataset == model.dataset && g.name == model.name));
        self.graphs.push(model);
        Ok(())
    }

    /// `;` 区切りで複数の `CREATE PROPERTY GRAPH` を並べたスクリプト（scripts/setup_bq.sql など）を順に登録する。
    /// 行頭が `--` の行はコメントとして読み飛ばす。
    pub fn add_graph_ddl_script(&mut self, script: &str) -> anyhow::Result<()> {
        for stmt in script.split(';') {
            let ddl: String = stmt.lines().filter(|l| !l.trim_start().starts_with("--")).collect::<Vec<_>>().join("\n");
            if !ddl.trim().is_empty() {
                self.add_graph_ddl(&ddl).map_err(|e| anyhow::anyhow!("{e}\n{ddl}"))?;
            }
        }
        Ok(())
    }

    /// golden（scripts/dryrun.sh が project ID を `<project>` に置き換えて保存したもの）の文面を、
    /// このカタログの project に戻す。project がなければそのまま。
    pub fn localize_golden(&self, golden_text: &str) -> String {
        match &self.project {
            Some(p) => golden_text.replace("<project>", p),
            None => golden_text.to_string(),
        }
    }

    pub fn table(&self, dataset: &str, table: &str) -> Option<&[Column]> {
        self.datasets.get(dataset)?.get(table).map(Vec::as_slice)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Verdict {
    pub ok: bool,
    pub error: Option<String>,
    pub schema: Option<Vec<Column>>,
}

/// 文そのものが `CREATE [OR REPLACE] PROPERTY GRAPH` かを構文木で判定する（コメントや文字列中の文言には反応しない）。
/// 構文エラーで parse できないものは graph DDL とみなさない（クエリとして解析され、エラーが報告される）。
pub fn is_graph_ddl(sql: &str) -> bool {
    new_module()
        .ok()
        .and_then(|mut m| m.parse_statement(sql).ok())
        .is_some_and(|p| p.root().kind() == "ASTCreatePropertyGraphStatement")
}

pub fn check(sql: &str, catalog: &Catalog) -> Verdict {
    let result = (|| -> Result<Vec<Column>, LocalError> {
        let mut module = new_module()?;
        // GRAPH_EXPAND は自前で展開する（構文エラーなどで parse できない場合は analyzer にそのまま任せる）
        let mut analyzed_sql = sql.to_string();
        // 注意: 同じ Module で parse_statement を先に呼ぶと、追加した言語機能（measure DDL）が
        // その後の analysis に効かなかった（原因は未調査）。スパイクでは parse 用に別インスタンスを使って回避。
        let parsed = new_module()?.parse_statement(sql).ok();
        // 派生 measure を含む graph DDL は、measure の参照を仮想列に置き換えて解析する
        let derived = match parsed.as_ref().filter(|p| p.root().kind() == "ASTCreatePropertyGraphStatement") {
            Some(p) => prepare_derived_measures(sql, p.root(), catalog)
                .map_err(|e| LocalError(format!("{} at {}", e.message, graph_expand::location(sql, e.offset))))?,
            None => None,
        };
        let mut gcat = match &derived {
            Some(d) => {
                analyzed_sql = d.sql.clone();
                to_googlesql_catalog(&d.catalog_for_analysis(catalog))
            }
            None => to_googlesql_catalog(catalog),
        };
        if let Some(parsed) = &parsed {
            match graph_expand::rewrite(sql, parsed.root(), &catalog.graphs) {
                Ok(Some(rw)) => {
                    gcat.tables.extend(rw.tables.iter().map(|(name, _, _, cols)| googlesql::TableDef {
                        name: name.clone(),
                        // measure 列は中身の型 T の列として登録し、AGG は max に書き換えてある
                        columns: cols.iter().map(|c| googlesql::ColumnDef { name: c.name.clone(), ty: to_column_type(&c.ty) }).collect(),
                    }));
                    analyzed_sql = rw.sql;
                }
                Ok(None) => {}
                Err(e) => return Err(LocalError(format!("{} at {}", e.message, graph_expand::location(sql, e.offset)))),
            }
        }
        let columns = module.analyze_output_columns_in(&analyzed_sql, &gcat)?;
        Ok(columns
            .iter()
            .map(|c| Column { name: c.name().to_string(), ty: c.type_name().to_string() })
            .collect())
    })();
    match result {
        // クエリは必ず 1 列以上を返す。列が空なら DDL などクエリ以外の文なのでスキーマは無し。
        Ok(schema) => Verdict { ok: true, error: None, schema: (!schema.is_empty()).then_some(schema) },
        Err(LocalError(message)) => Verdict { ok: false, error: Some(message), schema: None },
    }
}

/// 派生 measure の検査と型の導出（`derived_measure::prepare`）。式の型は element table に仮想列を足して `SELECT <式>` で求める
fn prepare_derived_measures(
    sql: &str,
    root: &googlesql::AstNode,
    catalog: &Catalog,
) -> Result<Option<derived_measure::Prepared>, graph_expand::SqlError> {
    let type_with = |dataset: &str, table: &str, extra: &[Column], expr: &str| -> anyhow::Result<String> {
        let extra: Vec<_> = extra.iter().map(|c| (dataset.to_string(), table.to_string(), c.clone())).collect();
        let v = check(&format!("select {expr} from {dataset}.{table}"), &derived_measure::with_columns(catalog, &extra));
        match v.schema.and_then(|s| s.into_iter().next()) {
            Some(col) if v.ok => Ok(col.ty),
            _ => anyhow::bail!(v.error.unwrap_or_else(|| "no output column".into())),
        }
    };
    derived_measure::prepare(sql, root, catalog, &type_with)
}

/// 出力列 -> （graph のプロパティ経由で）元テーブルの列
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LineageEdge {
    pub output: String,
    /// `dataset.graph.Element.property`（graph を経由しない場合は None）
    pub via: Option<String>,
    /// `dataset.table.column`
    pub source: String,
}

/// クエリの出力列ごとの column lineage。
/// スパイクでは GRAPH_EXPAND を読む単一 SELECT の列だけを対象にする（CTE やサブクエリは未対応）。
pub fn lineage(sql: &str, catalog: &Catalog) -> anyhow::Result<Vec<LineageEdge>> {
    let mut module = new_module()?;
    let parsed = module.parse_statement(sql)?;
    let rewritten = graph_expand::rewrite(sql, parsed.root(), &catalog.graphs)
        .map_err(|e| anyhow::anyhow!("{} at {}", e.message, graph_expand::location(sql, e.offset)))?;
    let Some(rw) = rewritten else { return Ok(vec![]) };

    let mut select_columns = Vec::new();
    find_kind(parsed.root(), "ASTSelectColumn", &mut select_columns);
    let mut edges = Vec::new();
    for column in select_columns {
        let children = column.children();
        let mut paths = Vec::new();
        collect_column_refs(&children[0], &mut paths);
        let refs: Vec<String> = paths.iter().filter_map(|p| p.children().last()?.text(sql)).map(str::to_string).collect();
        let output = children
            .iter()
            .find(|c| c.kind() == "ASTAlias")
            .and_then(|a| a.children().first()?.text(sql))
            .or_else(|| refs.first().map(String::as_str))
            .unwrap_or_default()
            .to_string();
        for r in &refs {
            for (_, dataset, graph_name, cols) in &rw.tables {
                let Some(col) = cols.iter().find(|c| c.name.eq_ignore_ascii_case(r)) else { continue };
                let graph = catalog.graphs.iter().find(|g| &g.dataset == dataset && &g.name == graph_name).expect("graph");
                let element = graph
                    .nodes
                    .iter()
                    .chain(graph.edges.iter().map(|e| &e.element))
                    .find(|e| e.alias == col.element)
                    .expect("element");
                let property = element.properties.iter().find(|p| p.name == col.property).expect("property");
                // プロパティ式（measure なら集計式）が読む element table の列
                let tables = new_module()?.referenced_tables_in(
                    &format!("select {} from {}.{}", property.expr_sql, element.dataset, element.table),
                    &to_googlesql_catalog(catalog),
                )?;
                for t in tables {
                    for c in t.columns() {
                        edges.push(LineageEdge {
                            output: output.clone(),
                            via: Some(format!("{dataset}.{graph_name}.{}.{}", element.alias, property.name)),
                            source: format!("{}.{}.{}", element.dataset, element.table, c),
                        });
                    }
                }
            }
        }
    }
    Ok(edges)
}

fn find_kind<'a>(node: &'a googlesql::AstNode, kind: &str, out: &mut Vec<&'a googlesql::AstNode>) {
    if node.kind() == kind {
        out.push(node);
    }
    for c in node.children() {
        find_kind(c, kind, out);
    }
}

/// 式中の列参照（関数名を除く ASTPathExpression）
fn collect_column_refs<'a>(node: &'a googlesql::AstNode, out: &mut Vec<&'a googlesql::AstNode>) {
    if node.kind() == "ASTPathExpression" {
        out.push(node);
        return;
    }
    let children = node.children();
    let skip = usize::from(node.kind() == "ASTFunctionCall");
    for c in &children[skip.min(children.len())..] {
        collect_column_refs(c, out);
    }
}

/// check 内部のエラー（BigQuery 形式に整形済みのメッセージ）
#[derive(Debug)]
struct LocalError(String);

impl std::fmt::Display for LocalError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for LocalError {}

impl From<googlesql::Error> for LocalError {
    fn from(e: googlesql::Error) -> Self {
        // GoogleSQL 自身のエラーは Display に付く `googlesql error: ` を落とし、本文だけを使う
        let message = match e {
            googlesql::Error::GoogleSql(sql_error) => sql_error.to_string(),
            other => other.to_string(),
        };
        Self(bigquery_style_message(&message))
    }
}

/// BigQuery に合わせた設定の GoogleSQL エンジン。measure DDL の機能 ID は起動時の自己診断で決めた値を使う。
fn new_module() -> Result<googlesql::Module, LocalError> {
    let feature = feature_selfcheck::measure_ddl_feature().map_err(|e| LocalError(e.to_string()))?;
    Ok(new_module_with(&[feature])?)
}

/// BigQuery に合わせた設定の GoogleSQL エンジン。`extra_features` は最大セット外で追加有効化する
/// `LanguageFeature` の wire 値（BigQuery Graph / Measures 用。feature_selfcheck 参照）。
pub(crate) fn new_module_with(extra_features: &[i32]) -> Result<googlesql::Module, googlesql::Error> {
    let mut module = googlesql::Module::new()?;
    module.set_product_mode(googlesql::ProductMode::External);
    module.enable_additional_language_features_raw(extra_features);
    // GRAPH_TABLE は reservable keyword。予約しないと関数呼び出しとして読まれ MATCH で構文エラーになる
    module.reserve_all_reservable_keywords(true);
    Ok(module)
}

/// GoogleSQL の `... [at 1:8]` を BigQuery の `... at [1:8]` 形式にそろえる
fn bigquery_style_message(message: &str) -> String {
    match message.trim_end().strip_suffix(']').and_then(|m| m.rsplit_once("[at ")) {
        Some((head, pos)) => format!("{}at [{}]", head, pos),
        None => message.to_string(),
    }
}

pub(crate) fn to_column_type(ty: &str) -> googlesql::ColumnType {
    sql_type::parse(ty).unwrap_or_else(|e| panic!("unsupported column type in catalog: {e}"))
}

fn to_table_def(name: &str, columns: &[Column]) -> googlesql::TableDef {
    googlesql::TableDef {
        name: name.to_string(),
        columns: columns
            .iter()
            .map(|c| googlesql::ColumnDef { name: c.name.clone(), ty: to_column_type(&c.ty) })
            .collect(),
    }
}

fn to_googlesql_catalog(catalog: &Catalog) -> googlesql::Catalog {
    let datasets: Vec<googlesql::NamedCatalog> = catalog
            .datasets
            .iter()
            .map(|(dataset, tables)| googlesql::NamedCatalog {
                name: dataset.clone(),
                catalog: googlesql::Catalog {
                    tables: tables.iter().map(|(t, cols)| to_table_def(t, cols)).collect(),
                    property_graphs: catalog
                        .graphs
                        .iter()
                        .filter(|g| &g.dataset == dataset)
                        .map(|g| to_property_graph_def(g, catalog))
                        .collect(),
                    ..Default::default()
                },
            })
            .collect();
    // project があれば `dataset.x` に加えて `project.dataset.x` でも引けるようにする
    // （graph の FullName が project 付きになり、GoogleSQL はそのパスで graph を引き直す）
    let project = catalog.project.iter().map(|p| googlesql::NamedCatalog {
        name: p.clone(),
        catalog: googlesql::Catalog { catalogs: datasets.clone(), ..Default::default() },
    });
    let catalogs = project.chain(datasets.iter().cloned()).collect();
    googlesql::Catalog { catalogs, ..Default::default() }
}

fn column_index(columns: &[Column], name: &str) -> u32 {
    columns.iter().position(|c| c.name == name).expect("column checked by DDL analysis") as u32
}

/// GRAPH_TABLE 用の graph 定義。measure プロパティは GRAPH_EXPAND 経由でしか参照できないので含めない。
fn to_property_graph_def(g: &GraphModel, catalog: &Catalog) -> googlesql::PropertyGraphDef {
    let element_parts = |e: &graph_model::Element| {
        let cols = catalog.table(&e.dataset, &e.table).expect("element table in catalog").to_vec();
        let label = googlesql::GraphLabelDef {
            name: e.alias.clone(),
            properties: e
                .properties
                .iter()
                .filter(|p| p.measure_type.is_none())
                .map(|p| googlesql::GraphPropertyDef {
                    name: p.name.clone(),
                    ty: to_column_type(&p.ty),
                    value_sql: p.expr_sql.clone(),
                })
                .collect(),
        };
        let key = e.key.iter().map(|k| column_index(&cols, k)).collect::<Vec<_>>();
        (cols, key, label)
    };
    let node_tables = g
        .nodes
        .iter()
        .map(|n| {
            let (cols, key_columns, label) = element_parts(n);
            googlesql::GraphNodeTableDef {
                name: n.alias.clone(),
                columns: cols.iter().map(|c| googlesql::ColumnDef { name: c.name.clone(), ty: to_column_type(&c.ty) }).collect(),
                key_columns,
                labels: vec![label],
            }
        })
        .collect();
    let node_cols = |alias: &str| {
        let n = g.nodes.iter().find(|n| n.alias == alias).expect("referenced node exists");
        catalog.table(&n.dataset, &n.table).expect("node table in catalog").to_vec()
    };
    let edge_tables = g
        .edges
        .iter()
        .map(|e| {
            let (cols, key_columns, label) = element_parts(&e.element);
            let reference = |r: &graph_model::NodeRef| googlesql::GraphNodeReferenceDef {
                node_table: r.node_alias.clone(),
                edge_columns: r.edge_columns.iter().map(|c| column_index(&cols, c)).collect(),
                node_columns: r.node_columns.iter().map(|c| column_index(&node_cols(&r.node_alias), c)).collect(),
            };
            googlesql::GraphEdgeTableDef {
                name: e.element.alias.clone(),
                columns: cols.iter().map(|c| googlesql::ColumnDef { name: c.name.clone(), ty: to_column_type(&c.ty) }).collect(),
                key_columns,
                labels: vec![label],
                source: reference(&e.source),
                destination: reference(&e.destination),
            }
        })
        .collect();
    // name_path を dataset.graph にする（vendor パッチで分割される）。FullName が dataset 付きでないと引き直しに失敗する
    // project があれば project.dataset.graph にし、型表示を BigQuery の GRAPH_NODE(`project`.dataset.graph) にそろえる
    let name = match &catalog.project {
        Some(p) => format!("{p}.{}.{}", g.dataset, g.name),
        None => format!("{}.{}", g.dataset, g.name),
    };
    googlesql::PropertyGraphDef { name, node_tables, edge_tables }
}
