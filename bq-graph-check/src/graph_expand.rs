//! GRAPH_EXPAND の自作部分（OSS の GoogleSQL には存在しない BigQuery 固有の TVF）。
//!
//! 1. graph のモデルから flatten 結果のスキーマ（`<element>_<property>`）を導出する
//! 2. クエリ中の `graph_expand('ds.g')` を、同じ文字数に空白で埋めた仮テーブル名に置き換える
//! 3. `agg(` を同じ文字数の `max(` に置き換える（measure 列は中身の型 T の列として登録するため）
//! 4. 「measure 列は AGG の中でしか参照できない」ルールを元 SQL の AST で検査する
//!
//! 置き換えは文字数を保つので、GoogleSQL が返すエラー位置は元 SQL の位置のまま使える。
use crate::graph_model::{Element, GraphModel, Property};
use crate::Catalog;
use googlesql::AstNode;
use std::collections::{HashMap, HashSet, VecDeque};
use std::ops::Range;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExpandColumn {
    pub name: String,
    pub ty: String,
    pub measure: bool,
    /// 由来の element 別名とプロパティ名（lineage 用）
    pub element: String,
    pub property: String,
}

/// 位置つきのエラー（byte offset は元 SQL 上）
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SqlError {
    pub message: String,
    pub offset: usize,
}

/// GRAPH_EXPAND（flatten_results => TRUE）の出力スキーマを導出する。
/// 規則は BigQuery の dry run の golden（scripts/setup_bq.sql の ge_* / ge2_* graph）から読み取ったもの:
/// - node が複数あるのに edge が無い graph と、root（入次数 0 の node）が複数ある graph は拒否する
/// - node は root から幅優先（同じ深さは edge の宣言順）に並べ、node 内はプロパティ名のバイト順、
///   そのあとにプロパティに無い key 列を `<node>_<key>` として足す
/// - 入次数 2 以上の node（とその子孫）は root からの経路ごとに展開し、列名に経路の edge 名を付ける
///   （`AToHub_Hub_customer_id`、`AToH_H_HToT_T_customer_id`）
///
/// エラー文は `Invalid table-valued function <関数名> ` に続く本文（呼び出し側で前置きを付ける）。
pub fn expand_schema(g: &GraphModel, catalog: &Catalog) -> anyhow::Result<Vec<ExpandColumn>> {
    anyhow::ensure!(
        g.nodes.len() <= 1 || !g.edges.is_empty(),
        "Graph must have at least one valid edge if there are multiple node tables."
    );
    let in_degree = |n: &str| g.edges.iter().filter(|e| e.destination.node_alias == n).count();
    let mut roots: Vec<&str> = g.nodes.iter().map(|n| n.alias.as_str()).filter(|n| in_degree(n) == 0).collect();
    roots.sort_unstable();
    anyhow::ensure!(
        roots.len() <= 1,
        "The graph has multiple root node tables ({}), but no start_node was provided. Please specify a start_node. Root node tables found: {}.",
        roots.len(),
        roots.join(", ")
    );
    let root = *roots.first().ok_or_else(|| anyhow::anyhow!("GRAPH_EXPAND requires a root node (in-degree 0), but the graph is cyclic"))?;

    let mut columns = Vec::new();
    // (node, 列名の前置き, 経路が 1 本だけか, root からの深さ)
    let mut queue = VecDeque::from([(root, root.to_string(), true, 0)]);
    while let Some((alias, prefix, single_path, depth)) = queue.pop_front() {
        // 循環のない経路の長さは node 数未満。超えたら root から到達できる循環がある
        anyhow::ensure!(depth < g.nodes.len(), "GRAPH_EXPAND requires an acyclic graph (cycle through {alias})");
        let node = g.nodes.iter().find(|n| n.alias == alias).expect("node in graph");
        columns.extend(node_columns(node, &prefix, catalog)?);
        for e in g.edges.iter().filter(|e| e.source.node_alias == alias) {
            let child = e.destination.node_alias.as_str();
            let child_single = single_path && in_degree(child) <= 1;
            let child_prefix = match (child_single, single_path) {
                (true, _) => child.to_string(),
                (false, true) => format!("{}_{child}", e.element.alias),
                (false, false) => format!("{prefix}_{}_{child}", e.element.alias),
            };
            queue.push_back((child, child_prefix, child_single, depth + 1));
        }
    }
    // プロパティを持つ edge は自身の列を出す（NO PROPERTIES の edge は node に inline され出力されない）
    for e in &g.edges {
        columns.extend(e.element.properties.iter().map(|p| ExpandColumn {
            name: format!("{}_{}", e.element.alias, p.name),
            ty: p.ty.clone(),
            measure: p.measure_type.is_some(),
            element: e.element.alias.clone(),
            property: p.name.clone(),
        }));
    }
    Ok(columns)
}

/// 1 つの node の列: プロパティ（名前のバイト順）、続いてプロパティに無い key 列
fn node_columns(node: &Element, prefix: &str, catalog: &Catalog) -> anyhow::Result<Vec<ExpandColumn>> {
    let column = |property: &str, ty: String, measure: bool| ExpandColumn {
        name: format!("{prefix}_{property}"),
        ty,
        measure,
        element: node.alias.clone(),
        property: property.to_string(),
    };
    let mut properties: Vec<&Property> = node.properties.iter().collect();
    properties.sort_by(|a, b| a.name.cmp(&b.name));
    let mut out: Vec<ExpandColumn> =
        properties.iter().map(|p| column(&p.name, p.ty.clone(), p.measure_type.is_some())).collect();
    for key in node.key.iter().filter(|k| !node.properties.iter().any(|p| p.name.eq_ignore_ascii_case(k))) {
        let ty = catalog
            .table(&node.dataset, &node.table)
            .and_then(|cols| cols.iter().find(|c| c.name.eq_ignore_ascii_case(key)))
            .map(|c| c.ty.clone())
            .ok_or_else(|| anyhow::anyhow!("key column {key} not found in {}.{}", node.dataset, node.table))?;
        out.push(column(key, ty, false));
    }
    Ok(out)
}

/// GRAPH_EXPAND を含むクエリの書き換え結果
#[derive(Debug, Clone)]
pub struct Rewritten {
    pub sql: String,
    /// 仮テーブル名 -> (graph の dataset, graph 名, 列)
    pub tables: Vec<(String, String, String, Vec<ExpandColumn>)>,
}

/// GRAPH_EXPAND を含まなければ None。
pub fn rewrite(sql: &str, root: &AstNode, catalog: &Catalog) -> Result<Option<Rewritten>, SqlError> {
    let graphs = &catalog.graphs;
    let mut tvfs = Vec::new();
    find_all(root, &|n| n.kind() == "ASTTVF" && callee_is(sql, n, "graph_expand"), &mut tvfs);
    if tvfs.is_empty() {
        return Ok(None);
    }

    let mut edits: Vec<(Range<usize>, String)> = Vec::new();
    let mut tables = Vec::new();
    for (i, tvf) in tvfs.iter().enumerate() {
        let span = tvf.byte_range().expect("TVF has a location");
        let literal = tvf
            .children()
            .iter()
            .find(|c| c.kind() == "ASTTVFArgument")
            .ok_or_else(|| SqlError { message: "GRAPH_EXPAND requires a graph name argument".into(), offset: span.start })?;
        let lit_text = literal.text(sql).unwrap_or_default();
        let lit_offset = literal.byte_range().map_or(span.start, |r| r.start);
        let path = lit_text.trim_matches(|c| c == '\'' || c == '"').replace('`', "");
        let parts: Vec<&str> = path.split('.').collect();
        let graph = (parts.len() >= 2)
            .then(|| (parts[parts.len() - 2], parts[parts.len() - 1]))
            .and_then(|(ds, name)| graphs.iter().find(|g| g.dataset == ds && g.name.eq_ignore_ascii_case(name)))
            .ok_or_else(|| SqlError { message: format!("Property graph not found: {path}"), offset: lit_offset })?;
        let callee = tvf.children().first().and_then(|c| c.text(sql)).unwrap_or("graph_expand");
        let columns = expand_schema(graph, catalog).map_err(|e| SqlError {
            message: format!("Invalid table-valued function {callee} {e}"),
            offset: span.start,
        })?;
        let name = format!("__ge{i}");
        let len = span.end - span.start;
        if name.len() > len {
            return Err(SqlError { message: "GRAPH_EXPAND call too short to rewrite".into(), offset: span.start });
        }
        edits.push((span, format!("{name:<len$}")));
        tables.push((name, graph.dataset.clone(), graph.name.clone(), columns));
    }

    let all_cols = tables.iter().flat_map(|(_, _, _, cols)| cols);
    let measures: HashSet<String> = all_cols.clone().filter(|c| c.measure).map(|c| c.name.to_ascii_lowercase()).collect();
    let expanded: HashMap<String, String> = all_cols.map(|c| (c.name.to_ascii_lowercase(), c.ty.clone())).collect();
    check_measure_usage(sql, root, 0, &measures, &expanded, &mut edits)?;

    edits.sort_by_key(|(r, _)| std::cmp::Reverse(r.start));
    let mut out = sql.to_string();
    for (range, text) in edits {
        debug_assert_eq!(range.end - range.start, text.len(), "rewrite must keep byte length");
        out.replace_range(range, &text);
    }
    Ok(Some(Rewritten { sql: out, tables }))
}

/// measure 列は AGG の引数としてだけ参照できる。AGG の関数名は max に置き換える。
/// `select_start` は node を囲む直近の SELECT の開始位置。BigQuery は AGG なしの measure 参照を
/// 列の位置ではなく SELECT 文の先頭（golden `expand_measure_without_agg` では [1:1]）で報告する。
fn check_measure_usage(
    sql: &str,
    node: &AstNode,
    select_start: usize,
    measures: &HashSet<String>,
    expanded: &HashMap<String, String>,
    edits: &mut Vec<(Range<usize>, String)>,
) -> Result<(), SqlError> {
    if node.kind() == "ASTFunctionCall" && callee_is(sql, node, "agg") {
        let callee = &node.children()[0];
        let range = callee.byte_range().expect("callee has a location");
        for arg in &node.children()[1..] {
            // GRAPH_EXPAND の非 measure 列を渡したときだけここで弾く。未知の名前は analyzer に任せる
            // （BigQuery と同じ "Unrecognized name" を位置つきで返させるため）。
            // BigQuery は AGG の呼び出し位置（golden `expand_agg_non_measure` では `agg(` の [3:3]）で報告する
            let name = (arg.kind() == "ASTPathExpression").then(|| path_last(sql, arg)).flatten();
            let found = match name {
                Some(c) if measures.contains(&c) => continue,
                Some(c) => match expanded.get(&c) {
                    Some(ty) => format!("Argument types: {ty} Signature: AGG(MEASURE<T1>) Argument 1: expected MEASURE<T1>, found {ty}"),
                    None => continue,
                },
                // 列以外の式は型を付けずに拒否する（BigQuery は式の型を found に出す）
                None => "Signature: AGG(MEASURE<T1>) Argument 1: expected MEASURE<T1>".to_string(),
            };
            return Err(SqlError { message: format!("No matching signature for aggregate function AGG {found}"), offset: node.byte_range().map_or(range.start, |r| r.start) });
        }
        edits.push((range, "max".into()));
        return Ok(());
    }
    if node.kind() == "ASTPathExpression" && path_last(sql, node).is_some_and(|c| measures.contains(&c)) {
        return Err(SqlError {
            message: "Returning expressions of type MEASURE is not allowed. Use AGG to aggregate MEASURE types.".into(),
            offset: select_start,
        });
    }
    let select_start = match node.kind() {
        "ASTSelect" => node.byte_range().map_or(select_start, |r| r.start),
        _ => select_start,
    };
    let children = node.children();
    // 関数呼び出しの先頭の子は関数名なので列参照として扱わない
    let skip = usize::from(node.kind() == "ASTFunctionCall");
    for child in &children[skip.min(children.len())..] {
        check_measure_usage(sql, child, select_start, measures, expanded, edits)?;
    }
    Ok(())
}

fn callee_is(sql: &str, node: &AstNode, name: &str) -> bool {
    node.children().first().and_then(|c| c.text(sql)).is_some_and(|t| t.eq_ignore_ascii_case(name))
}

fn path_last(sql: &str, path: &AstNode) -> Option<String> {
    path.children().last().and_then(|i| i.text(sql)).map(|t| t.trim_matches('`').to_ascii_lowercase())
}

fn find_all<'a>(node: &'a AstNode, pred: &dyn Fn(&AstNode) -> bool, out: &mut Vec<&'a AstNode>) {
    if pred(node) {
        out.push(node);
    }
    for c in node.children() {
        find_all(c, pred, out);
    }
}

/// byte offset を BigQuery 形式の `[line:column]`（1 始まり、列は文字数）に変換する
pub fn location(sql: &str, offset: usize) -> String {
    let before = &sql[..offset.min(sql.len())];
    let line = before.matches('\n').count() + 1;
    let col = before.rsplit('\n').next().unwrap_or("").chars().count() + 1;
    format!("[{line}:{col}]")
}
