//! 派生 measure（`MEASURE(SUM(amount) / AGG(order_count))` のように、AGG で同じ element の別の measure を参照する measure）。
//!
//! OSS の GoogleSQL は measure の式の中で別の measure を名前で引けない（`Unrecognized name`）。そこで DDL を解析する前に:
//! 1. element ごとに measure 間の依存（AGG の引数）を AST から読み、BigQuery と同じ順で循環と AGG なしの参照を検査する
//! 2. 参照先の measure の型を依存順に求める（element table に `SELECT <式>` をかける。参照先は仮想列として足す）
//! 3. `agg(` を同じ文字数の `max(` に置き換え、参照先の measure を中身の型 T の仮想列として element table に足して解析させる
//!    （GRAPH_EXPAND と同じ手口。文字数を保つので GoogleSQL のエラー位置は元 DDL の位置のまま使える）
//!
//! 未定義の measure の参照は書き換えずに残し、GoogleSQL に BigQuery と同じ `Unrecognized name` を返させる。
use crate::graph_expand::SqlError;
use crate::{Catalog, Column};
use googlesql::AstNode;
use std::collections::HashSet;
use std::ops::Range;

/// (dataset, table, 足す仮想列, 式) -> 式の型
pub type TypeWith<'a> = dyn Fn(&str, &str, &[Column], &str) -> anyhow::Result<String> + 'a;

/// 派生 measure を GoogleSQL で解析できる形にした DDL
#[derive(Debug, Clone)]
pub struct Prepared {
    /// AGG(同じ element の measure) を MAX(...) に置き換えた DDL（元と同じ文字数）
    pub sql: String,
    /// 解析用に element table へ足す仮想列: (dataset, table, 列)。AGG で参照される measure（型は中身の型 T）
    pub columns: Vec<(String, String, Column)>,
    /// measure ごとの型（依存先の型から導出したもの）
    pub measure_types: Vec<MeasureType>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MeasureType {
    pub element: String,
    pub dataset: String,
    pub table: String,
    pub name: String,
    /// MEASURE(...) の中身の式（graph_model::Property::expr_sql と同じ）
    pub expr_sql: String,
    pub ty: String,
}

impl Prepared {
    /// `catalog` の element table に仮想列を足したカタログ（既にある列名は足さない）
    pub fn catalog_for_analysis(&self, catalog: &Catalog) -> Catalog {
        with_columns(catalog, &self.columns)
    }
}

/// `catalog` の (dataset, table) に列を足したコピー
pub fn with_columns(catalog: &Catalog, columns: &[(String, String, Column)]) -> Catalog {
    let mut out = catalog.clone();
    for (dataset, table, column) in columns {
        if let Some(cols) = out.datasets.get_mut(dataset).and_then(|d| d.get_mut(table))
            && !cols.iter().any(|c| c.name.eq_ignore_ascii_case(&column.name))
        {
            cols.push(column.clone());
        }
    }
    out
}

/// `CREATE PROPERTY GRAPH` の measure 間の参照を検査し、派生 measure があれば解析用の DDL と型を返す。
/// 派生 measure がなければ None（従来どおり GoogleSQL にそのまま解析させる）。
pub fn prepare(sql: &str, root: &AstNode, catalog: &Catalog, type_with: &TypeWith) -> Result<Option<Prepared>, SqlError> {
    let elements = elements(sql, root);
    let edits: Vec<Range<usize>> = elements.iter().flat_map(|e| e.agg_edits()).collect();
    // AGG で参照される measure は仮想列として element table に足す。ほかの element（同じ table を使うもの）からは見えてはいけない
    let virtual_names: Vec<(String, String, String)> = elements
        .iter()
        .flat_map(|e| e.agg_targets().into_iter().map(move |m| (e.dataset.clone(), e.table.clone(), m)))
        .filter(|(ds, t, m)| !catalog.table(ds, t).is_some_and(|cols| cols.iter().any(|c| c.name.eq_ignore_ascii_case(m))))
        .collect();
    let mut orders = Vec::new();
    for element in &elements {
        let hidden: HashSet<&str> = virtual_names
            .iter()
            .filter(|(ds, t, _)| ds == &element.dataset && t == &element.table)
            .map(|(_, _, m)| m.as_str())
            .collect();
        orders.push(element.resolution_order(&hidden)?);
    }
    if edits.is_empty() {
        return Ok(None);
    }

    let mut rewritten = sql.to_string();
    for range in edits {
        rewritten.replace_range(range, "max");
    }
    let mut measure_types = Vec::new();
    let mut columns = Vec::new();
    for (element, order) in elements.iter().zip(orders) {
        let targets = element.agg_targets();
        let mut resolved: Vec<Column> = Vec::new();
        for i in order {
            let p = &element.properties[i];
            let expr = &rewritten[p.expr.clone()];
            // 型付けに失敗したら（式そのもののエラー）DDL の解析で同じエラーが位置つきで出る。
            // ここでは仮の型で列だけ足し、参照元の解析が先に `Unrecognized name` で止まらないようにする
            let ty = type_with(&element.dataset, &element.table, &resolved, expr).unwrap_or_else(|_| "INT64".into());
            if targets.contains(&p.name.to_ascii_lowercase()) {
                resolved.push(Column { name: p.name.clone(), ty: ty.clone() });
            }
            measure_types.push(MeasureType {
                element: element.alias.clone(),
                dataset: element.dataset.clone(),
                table: element.table.clone(),
                name: p.name.clone(),
                expr_sql: sql[p.expr.clone()].to_string(),
                ty,
            });
        }
        columns.extend(resolved.into_iter().map(|c| (element.dataset.clone(), element.table.clone(), c)));
    }
    Ok(Some(Prepared { sql: rewritten, columns, measure_types }))
}

struct ElementInfo {
    alias: String,
    dataset: String,
    table: String,
    properties: Vec<PropertyInfo>,
}

struct PropertyInfo {
    name: String,
    measure: bool,
    /// プロパティ値の式の開始位置（measure なら `MEASURE(` の位置。BigQuery は循環をここで報告する）
    start: usize,
    /// measure なら MEASURE(...) の中身、そうでなければ値の式の範囲
    expr: Range<usize>,
    refs: Vec<NameRef>,
}

/// 式の中の名前の参照（出現順）
struct NameRef {
    /// 書かれたとおりの名前
    name: String,
    offset: usize,
    /// `AGG(name)` の関数名の範囲（AGG の引数でなければ None）
    agg_callee: Option<Range<usize>>,
}

impl ElementInfo {
    fn measure_index(&self, name: &str) -> Option<usize> {
        self.properties.iter().position(|p| p.measure && p.name.eq_ignore_ascii_case(name))
    }

    /// measure の式の中で、AGG の引数として参照される同じ element の measure（小文字）
    fn agg_targets(&self) -> HashSet<String> {
        self.measure_refs().filter(|r| r.agg_callee.is_some()).map(|r| r.name.to_ascii_lowercase()).collect()
    }

    /// AGG(同じ element の measure) の関数名の範囲
    fn agg_edits(&self) -> Vec<Range<usize>> {
        self.measure_refs().filter_map(|r| r.agg_callee.clone()).collect()
    }

    fn measure_refs(&self) -> impl Iterator<Item = &NameRef> {
        self.properties
            .iter()
            .filter(|p| p.measure)
            .flat_map(|p| p.refs.iter())
            .filter(|r| self.measure_index(&r.name).is_some())
    }

    /// measure を依存先から順に並べる（プロパティの index）。BigQuery と同じく宣言順に解決を始め、
    /// 式の中の参照を出現順にたどる。`hidden` は仮想列として足すが、この element からは名前で引けないもの。
    fn resolution_order(&self, hidden: &HashSet<&str>) -> Result<Vec<usize>, SqlError> {
        let mut order = Vec::new();
        let mut stack = Vec::new();
        for (i, p) in self.properties.iter().enumerate() {
            if p.measure {
                self.resolve(i, hidden, &mut stack, &mut order)?;
            } else if let Some(r) = p.refs.iter().find(|r| hidden.contains(&*r.name.to_ascii_lowercase())) {
                return Err(unrecognized(r));
            }
        }
        Ok(order)
    }

    fn resolve(&self, i: usize, hidden: &HashSet<&str>, stack: &mut Vec<usize>, order: &mut Vec<usize>) -> Result<(), SqlError> {
        if order.contains(&i) {
            return Ok(());
        }
        let p = &self.properties[i];
        if stack.contains(&i) {
            let message = if stack.len() == 1 {
                format!("The column {} is recursive", p.name)
            } else {
                let names: Vec<&str> = stack.iter().map(|&j| self.properties[j].name.as_str()).collect();
                format!(
                    "Recursive dependencies detected when resolving column {}, which include objects ({})",
                    names[0],
                    names.join(", ")
                )
            };
            return Err(SqlError { message, offset: p.start });
        }
        stack.push(i);
        for r in &p.refs {
            match (self.measure_index(&r.name), &r.agg_callee) {
                (Some(j), Some(_)) => self.resolve(j, hidden, stack, order)?,
                (Some(_), None) => {
                    return Err(SqlError {
                        message: "MEASURE-typed arguments are only permitted in the AGG function".into(),
                        offset: r.offset,
                    });
                }
                (None, _) if hidden.contains(&*r.name.to_ascii_lowercase()) => return Err(unrecognized(r)),
                (None, _) => {}
            }
        }
        stack.pop();
        order.push(i);
        Ok(())
    }
}

fn unrecognized(r: &NameRef) -> SqlError {
    SqlError { message: format!("Unrecognized name: {}", r.name), offset: r.offset }
}

/// DDL の element（node → edge の順）とプロパティ
fn elements(sql: &str, root: &AstNode) -> Vec<ElementInfo> {
    root.children()
        .iter()
        .filter(|c| c.kind() == "ASTGraphElementTableList")
        .flat_map(|list| list.children().iter())
        .filter_map(|e| element(sql, e))
        .collect()
}

fn element(sql: &str, node: &AstNode) -> Option<ElementInfo> {
    let children = node.children();
    let path = children.first()?.text(sql)?.replace('`', "");
    let parts: Vec<&str> = path.split('.').collect();
    let [.., dataset, table] = parts.as_slice() else { return None };
    let alias = alias_of(sql, node).unwrap_or_else(|| table.to_string());
    let mut properties = Vec::new();
    collect_properties(sql, node, &mut properties);
    Some(ElementInfo { alias, dataset: dataset.to_string(), table: table.to_string(), properties })
}

fn alias_of(sql: &str, node: &AstNode) -> Option<String> {
    let alias = node.children().iter().find(|c| c.kind() == "ASTAlias")?;
    alias.children().first()?.text(sql).map(str::to_string)
}

fn collect_properties(sql: &str, node: &AstNode, out: &mut Vec<PropertyInfo>) {
    for child in node.children() {
        if child.kind() == "ASTGraphDerivedProperty" {
            out.extend(property(sql, child));
        } else {
            collect_properties(sql, child, out);
        }
    }
}

fn property(sql: &str, node: &AstNode) -> Option<PropertyInfo> {
    let value = node.children().first()?;
    let measure = value.kind() == "ASTFunctionCall" && callee_is(sql, value, "measure");
    let expr_node = if measure { value.children().get(1)? } else { value };
    let expr = expr_node.byte_range()?;
    let name = alias_of(sql, node).unwrap_or_else(|| sql[expr.clone()].to_string());
    let mut refs = Vec::new();
    collect_refs(sql, expr_node, &mut refs);
    Some(PropertyInfo { name, measure, start: value.byte_range()?.start, expr, refs })
}

/// 式の中の 1 語の名前の参照を出現順に集める（関数名は除く）
fn collect_refs(sql: &str, node: &AstNode, out: &mut Vec<NameRef>) {
    let children = node.children();
    match node.kind() {
        "ASTPathExpression" => {
            if let ([ident], Some(range)) = (children, node.byte_range()) {
                out.extend(ident.text(sql).map(|t| NameRef { name: t.trim_matches('`').to_string(), offset: range.start, agg_callee: None }));
            }
        }
        "ASTFunctionCall" => {
            if callee_is(sql, node, "agg")
                && let [callee, arg] = children
            {
                let before = out.len();
                collect_refs(sql, arg, out);
                // AGG(<名前>) の形だけを measure の参照とみなす
                if out.len() == before + 1 && arg.kind() == "ASTPathExpression" {
                    out[before].agg_callee = callee.byte_range();
                }
                return;
            }
            for c in children.iter().skip(1) {
                collect_refs(sql, c, out);
            }
        }
        _ => {
            for c in children {
                collect_refs(sql, c, out);
            }
        }
    }
}

fn callee_is(sql: &str, node: &AstNode, name: &str) -> bool {
    node.children().first().and_then(|c| c.text(sql)).is_some_and(|t| t.eq_ignore_ascii_case(name))
}
