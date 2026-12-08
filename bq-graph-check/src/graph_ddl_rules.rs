//! `CREATE PROPERTY GRAPH` の、GoogleSQL の analyzer が見ない BigQuery 固有の規則。
//!
//! - measure の式はプロパティしか参照できない（golden `ddl_measure_non_property`:
//!   `Columns are not supported in graph measure property expressions`、位置は参照した列）
//!
//! analyzer の検査（存在しない列など）が先に報告されるよう、呼び出し側は analyzer が通ったあとに使う。
use crate::graph_expand::SqlError;
use googlesql::AstNode;

/// graph DDL の構文木を検査する。DDL でなければ何もしない。
pub fn check(sql: &str, root: &AstNode) -> Result<(), SqlError> {
    if root.kind() != "ASTCreatePropertyGraphStatement" {
        return Ok(());
    }
    for list in root.children().iter().filter(|c| c.kind() == "ASTGraphElementTableList") {
        for element in list.children() {
            let mut properties = Vec::new();
            collect(element, "ASTGraphDerivedProperty", &mut properties);
            let names: Vec<String> = properties.iter().filter_map(|p| property_name(sql, p)).collect();
            for measure in properties.iter().filter_map(|p| measure_expr(sql, p)) {
                let mut refs = Vec::new();
                column_refs(measure, &mut refs);
                if let Some(col) = refs.into_iter().find(|r| {
                    let name = r.children().first().and_then(|i| i.text(sql)).unwrap_or_default().trim_matches('`');
                    !names.iter().any(|n| n.eq_ignore_ascii_case(name))
                }) {
                    return Err(SqlError {
                        message: "Columns are not supported in graph measure property expressions".into(),
                        offset: col.byte_range().map_or(0, |r| r.start),
                    });
                }
            }
        }
    }
    Ok(())
}

/// プロパティ名（別名、無ければ式そのもの）
fn property_name(sql: &str, property: &AstNode) -> Option<String> {
    let children = property.children();
    let alias = children.iter().find(|c| c.kind() == "ASTAlias").and_then(|a| a.children().first());
    alias.or_else(|| children.first())?.text(sql).map(|t| t.trim_matches('`').to_string())
}

/// `MEASURE(<式>)` なら中身の式
fn measure_expr<'a>(sql: &str, property: &'a AstNode) -> Option<&'a AstNode> {
    let value = property.children().first()?;
    let callee = value.children().first()?.text(sql)?;
    (value.kind() == "ASTFunctionCall" && callee.eq_ignore_ascii_case("measure")).then(|| value.children().get(1)).flatten()
}

fn collect<'a>(node: &'a AstNode, kind: &str, out: &mut Vec<&'a AstNode>) {
    for c in node.children() {
        if c.kind() == kind {
            out.push(c);
        } else {
            collect(c, kind, out);
        }
    }
}

/// 式中の列参照（関数名を除く ASTPathExpression）
fn column_refs<'a>(node: &'a AstNode, out: &mut Vec<&'a AstNode>) {
    if node.kind() == "ASTPathExpression" {
        out.push(node);
        return;
    }
    let children = node.children();
    let skip = usize::from(node.kind() == "ASTFunctionCall");
    for c in &children[skip.min(children.len())..] {
        column_refs(c, out);
    }
}
