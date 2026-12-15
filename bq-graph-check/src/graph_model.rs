//! `CREATE PROPERTY GRAPH` の構文木から graph の構造（element / key / property / measure）を取り出す。
//!
//! GoogleSQL の analyzer は DDL を検証しても catalog に graph を登録しないため、
//! 名前と構造は AST から読み、型は呼び出し側の `TypeOf`（element table に対する式の型付け）で決める。
use googlesql::AstNode;

/// (dataset, table, 式) -> 式の型。存在しない table / 列ならエラー。
pub type TypeOf<'a> = dyn Fn(&str, &str, &str) -> anyhow::Result<String> + 'a;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GraphModel {
    /// `dataset.graph`
    pub dataset: String,
    pub name: String,
    pub nodes: Vec<Element>,
    pub edges: Vec<Edge>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Element {
    /// element の別名（= default label）
    pub alias: String,
    pub dataset: String,
    pub table: String,
    pub key: Vec<String>,
    pub properties: Vec<Property>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Property {
    pub name: String,
    /// 値の式（measure の場合は MEASURE(...) の中身の集計式）
    pub expr_sql: String,
    /// measure なら Some(集計結果の型)
    pub measure_type: Option<String>,
    /// プロパティ値の型（measure は集計結果の型）
    pub ty: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Edge {
    pub element: Element,
    pub source: NodeRef,
    pub destination: NodeRef,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NodeRef {
    pub node_alias: String,
    pub edge_columns: Vec<String>,
    pub node_columns: Vec<String>,
}

/// AST から graph のモデルを作る。
pub fn from_ddl(
    sql: &str,
    root: &AstNode,
    type_of: &TypeOf,
) -> anyhow::Result<GraphModel> {
    anyhow::ensure!(root.kind() == "ASTCreatePropertyGraphStatement", "not a CREATE PROPERTY GRAPH statement");
    let children = root.children();
    let (dataset, name) = split_path(&path_text(sql, &children[0]))?;
    let lists: Vec<&AstNode> = children.iter().filter(|c| c.kind() == "ASTGraphElementTableList").collect();
    let nodes = lists
        .first()
        .map(|l| l.children().iter().map(|e| element(sql, e, type_of)).collect::<anyhow::Result<Vec<_>>>())
        .transpose()?
        .unwrap_or_default();
    let edges = lists
        .get(1)
        .map(|l| l.children().iter().map(|e| edge(sql, e, type_of)).collect::<anyhow::Result<Vec<_>>>())
        .transpose()?
        .unwrap_or_default();
    Ok(GraphModel { dataset, name, nodes, edges })
}

fn edge(
    sql: &str,
    node: &AstNode,
    type_of: &TypeOf,
) -> anyhow::Result<Edge> {
    let element = element(sql, node, type_of)?;
    let refs: Vec<NodeRef> = node
        .children()
        .iter()
        .filter(|c| c.kind() == "ASTGraphNodeTableReference")
        .map(|r| {
            let parts = r.children();
            let lists: Vec<Vec<String>> =
                parts.iter().filter(|p| p.kind() == "ASTColumnList").map(|l| identifiers(sql, l)).collect();
            NodeRef {
                node_alias: parts[0].text(sql).unwrap_or_default().to_string(),
                edge_columns: lists.first().cloned().unwrap_or_default(),
                node_columns: lists.get(1).cloned().unwrap_or_default(),
            }
        })
        .collect();
    anyhow::ensure!(refs.len() == 2, "edge {} needs SOURCE and DESTINATION", element.alias);
    let mut it = refs.into_iter();
    Ok(Edge { element, source: it.next().unwrap(), destination: it.next().unwrap() })
}

fn element(
    sql: &str,
    node: &AstNode,
    type_of: &TypeOf,
) -> anyhow::Result<Element> {
    let children = node.children();
    let (dataset, table) = split_path(&path_text(sql, &children[0]))?;
    let alias = children
        .iter()
        .find(|c| c.kind() == "ASTAlias")
        .and_then(|a| a.children().first())
        .and_then(|i| i.text(sql))
        .unwrap_or(&table)
        .to_string();
    let key = children.iter().find(|c| c.kind() == "ASTColumnList").map(|l| identifiers(sql, l)).unwrap_or_default();
    let mut properties = Vec::new();
    collect_properties(sql, node, &|expr: &str| type_of(&dataset, &table, expr), &mut properties)?;
    Ok(Element { alias, dataset, table, key, properties })
}

fn collect_properties(
    sql: &str,
    node: &AstNode,
    expr_type: &dyn Fn(&str) -> anyhow::Result<String>,
    out: &mut Vec<Property>,
) -> anyhow::Result<()> {
    for child in node.children() {
        if child.kind() == "ASTGraphDerivedProperty" {
            out.push(property(sql, child, expr_type)?);
        } else {
            collect_properties(sql, child, expr_type, out)?;
        }
    }
    Ok(())
}

fn property(sql: &str, node: &AstNode, expr_type: &dyn Fn(&str) -> anyhow::Result<String>) -> anyhow::Result<Property> {
    let children = node.children();
    let value = &children[0];
    let alias = children
        .iter()
        .find(|c| c.kind() == "ASTAlias")
        .and_then(|a| a.children().first())
        .and_then(|i| i.text(sql))
        .map(str::to_string);
    let is_measure = value.kind() == "ASTFunctionCall"
        && value.children().first().and_then(|f| f.text(sql)).is_some_and(|f| f.eq_ignore_ascii_case("measure"));
    let expr_node = if is_measure { &value.children()[1] } else { value };
    let expr_sql = expr_node.text(sql).unwrap_or_default().to_string();
    let name = alias.unwrap_or_else(|| expr_sql.clone());
    let ty = expr_type(&expr_sql).map_err(|e| anyhow::anyhow!("property {name}: {e}"))?;
    Ok(Property { name, expr_sql, measure_type: is_measure.then(|| ty.clone()), ty })
}

fn identifiers(sql: &str, list: &AstNode) -> Vec<String> {
    list.children().iter().filter_map(|i| i.text(sql)).map(str::to_string).collect()
}

fn path_text(sql: &str, node: &AstNode) -> String {
    node.text(sql).unwrap_or_default().replace('`', "")
}

/// `dataset.name` / `project.dataset.name` を (dataset, name) に分ける
fn split_path(path: &str) -> anyhow::Result<(String, String)> {
    let parts: Vec<&str> = path.split('.').collect();
    anyhow::ensure!(parts.len() >= 2, "expected dataset-qualified name: {path}");
    Ok((parts[parts.len() - 2].to_string(), parts[parts.len() - 1].to_string()))
}
