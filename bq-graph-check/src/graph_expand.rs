//! GRAPH_EXPAND の自作部分（OSS の GoogleSQL には存在しない BigQuery 固有の TVF）。
//!
//! 1. graph のモデルから flatten 結果のスキーマ（`<element>_<property>`）を導出する
//! 2. クエリ中の `graph_expand('ds.g')` を、同じ文字数に空白で埋めた仮テーブル名に置き換える
//! 3. `agg(` を同じ文字数の `max(` に置き換える（measure 列は中身の型 T の列として登録するため）
//! 4. 「measure 列は AGG の中でしか参照できない」ルールを元 SQL の AST で検査する
//!
//! 置き換えは文字数を保つので、GoogleSQL が返すエラー位置は元 SQL の位置のまま使える。
use crate::graph_model::{Edge, Element, GraphModel, Property};
use googlesql::AstNode;
use std::collections::{BTreeMap, HashSet, VecDeque};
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
/// BigQuery のドキュメントにある入力制約のうち、root が 1 つ・入次数 1 以下・全 node 到達可能を検査する。
pub fn expand_schema(g: &GraphModel) -> anyhow::Result<Vec<ExpandColumn>> {
    let mut in_degree: BTreeMap<&str, usize> = g.nodes.iter().map(|n| (n.alias.as_str(), 0)).collect();
    for e in &g.edges {
        *in_degree.entry(e.destination.node_alias.as_str()).or_default() += 1;
    }
    if let Some((node, _)) = in_degree.iter().find(|(_, d)| **d > 1) {
        anyhow::bail!("GRAPH_EXPAND requires every node to have in-degree at most 1, but {node} has more");
    }
    let roots: Vec<&str> = in_degree.iter().filter(|(_, d)| **d == 0).map(|(n, _)| *n).collect();
    anyhow::ensure!(roots.len() == 1, "GRAPH_EXPAND requires exactly one root node (in-degree 0), found {roots:?}");

    // root から edge（source -> destination）を幅優先でたどる（BigQuery の列順。golden `expand_bfs_order`）。
    // 入次数 1 以下 + 到達チェックで循環も弾ける。各 node は、そこへ入る edge と組にして並べる
    let mut order: Vec<(&str, Option<&Edge>)> = Vec::new();
    let mut queue = VecDeque::from([(roots[0], None)]);
    let mut seen = HashSet::new();
    while let Some((n, via)) = queue.pop_front() {
        if !seen.insert(n) {
            anyhow::bail!("GRAPH_EXPAND requires an acyclic graph (cycle through {n})");
        }
        order.push((n, via));
        for e in g.edges.iter().filter(|e| e.source.node_alias == n) {
            queue.push_back((e.destination.node_alias.as_str(), Some(e)));
        }
    }
    let unreachable: Vec<&str> = g.nodes.iter().map(|n| n.alias.as_str()).filter(|n| !seen.contains(n)).collect();
    anyhow::ensure!(unreachable.is_empty(), "GRAPH_EXPAND requires every node to be reachable from the root, unreachable: {unreachable:?}");

    let mut columns = Vec::new();
    for (alias, via) in order {
        // プロパティを持つ edge は、行き先の node の直前に自身の列を出す（NO PROPERTIES の edge は出力されない）
        if let Some(e) = via.filter(|e| !e.element.properties.is_empty()) {
            columns.extend(element_columns(&e.element));
        }
        columns.extend(element_columns(g.nodes.iter().find(|n| n.alias == alias).expect("node in graph")));
    }
    Ok(columns)
}

/// element 1 つ分の列: 全ラベルのプロパティを名前順に並べ、プロパティにない KEY 列を後ろに足す
/// （golden `expand_multi_label` / `expand_edge_key` / `expand_node_key`）
fn element_columns(e: &Element) -> Vec<ExpandColumn> {
    let column = |property: &str, ty: &str, measure: bool| ExpandColumn {
        name: format!("{}_{}", e.alias, property),
        ty: ty.to_string(),
        measure,
        element: e.alias.clone(),
        property: property.to_string(),
    };
    let mut properties: Vec<&Property> = e.properties.iter().collect();
    properties.sort_by_key(|p| p.name.to_ascii_lowercase());
    let keys = e
        .key
        .iter()
        .zip(&e.key_types)
        .filter(|(k, _)| !e.properties.iter().any(|p| p.name.eq_ignore_ascii_case(k)))
        .map(|(k, ty)| column(k, ty, false));
    properties.iter().map(|p| column(&p.name, &p.ty, p.measure_type.is_some())).chain(keys).collect()
}

/// GRAPH_EXPAND を含むクエリの書き換え結果
#[derive(Debug, Clone)]
pub struct Rewritten {
    pub sql: String,
    /// 仮テーブル名 -> (graph の dataset, graph 名, 列)
    pub tables: Vec<(String, String, String, Vec<ExpandColumn>)>,
}

/// GRAPH_EXPAND を含まなければ None。
pub fn rewrite(sql: &str, root: &AstNode, graphs: &[GraphModel]) -> Result<Option<Rewritten>, SqlError> {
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
        let columns = expand_schema(graph).map_err(|e| SqlError { message: e.to_string(), offset: span.start })?;
        let name = format!("__ge{i}");
        let len = span.end - span.start;
        if name.len() > len {
            return Err(SqlError { message: "GRAPH_EXPAND call too short to rewrite".into(), offset: span.start });
        }
        edits.push((span, format!("{name:<len$}")));
        tables.push((name, graph.dataset.clone(), graph.name.clone(), columns));
    }

    let all_cols = |measure_only: bool| -> HashSet<String> {
        tables
            .iter()
            .flat_map(|(_, _, _, cols)| cols.iter().filter(move |c| c.measure || !measure_only).map(|c| c.name.to_ascii_lowercase()))
            .collect()
    };
    let (measures, expanded) = (all_cols(true), all_cols(false));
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
    expanded: &HashSet<String>,
    edits: &mut Vec<(Range<usize>, String)>,
) -> Result<(), SqlError> {
    if node.kind() == "ASTFunctionCall" && callee_is(sql, node, "agg") {
        let callee = &node.children()[0];
        let range = callee.byte_range().expect("callee has a location");
        for arg in &node.children()[1..] {
            // GRAPH_EXPAND の非 measure 列を渡したときだけここで弾く。未知の名前は analyzer に任せる
            // （BigQuery と同じ "Unrecognized name" を位置つきで返させるため）
            let name = (arg.kind() == "ASTPathExpression").then(|| path_last(sql, arg)).flatten();
            let non_measure_expand_col = name.as_ref().is_some_and(|c| expanded.contains(c) && !measures.contains(c));
            if non_measure_expand_col || (arg.kind() != "ASTPathExpression") {
                return Err(SqlError {
                    message: "AGG requires a MEASURE argument (a measure column returned by GRAPH_EXPAND)".into(),
                    offset: arg.byte_range().map_or(range.start, |r| r.start),
                });
            }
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
