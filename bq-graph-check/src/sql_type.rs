//! カタログの型名（GoogleSQL の型の文字列表記。例: `STRUCT<id INT64, name STRING>`）と
//! エンジンの `googlesql::ColumnType` の相互変換。
use googlesql::{ColumnType as T, StructField};

/// GoogleSQL の型の文字列表記を `ColumnType` に変換する。
pub fn parse(ty: &str) -> anyhow::Result<T> {
    let ty = ty.trim();
    if let Some(inner) = generic_arg(ty, "STRUCT") {
        let fields = split_top_level(inner)
            .into_iter()
            .map(|field| {
                let (name, field_ty) = field.trim().split_once(char::is_whitespace).ok_or_else(|| anyhow::anyhow!("struct field needs a name and a type: {field}"))?;
                Ok(StructField { name: name.to_string(), ty: parse(field_ty)? })
            })
            .collect::<anyhow::Result<_>>()?;
        return Ok(T::Struct(fields));
    }
    if let Some(inner) = generic_arg(ty, "ARRAY") {
        return Ok(T::Array(Box::new(parse(inner)?)));
    }
    if let Some(inner) = generic_arg(ty, "RANGE") {
        return Ok(T::Range(Box::new(parse(inner)?)));
    }
    Ok(match ty {
        "INT64" => T::Int64,
        "STRING" => T::String,
        "BOOL" => T::Bool,
        "FLOAT64" => T::Float64,
        "NUMERIC" => T::Numeric,
        "BIGNUMERIC" => T::BigNumeric,
        "DATE" => T::Date,
        "DATETIME" => T::Datetime,
        "TIMESTAMP" => T::Timestamp,
        "BYTES" => T::Bytes,
        "JSON" => T::Json,
        "TIME" => T::Time,
        "INTERVAL" => T::Interval,
        "GEOGRAPHY" => T::Geography,
        other => anyhow::bail!("unsupported column type: {other}"),
    })
}

/// `NAME<...>` の `...` を返す
fn generic_arg<'a>(ty: &'a str, name: &str) -> Option<&'a str> {
    let rest = ty.strip_prefix(name)?.trim_start();
    rest.strip_prefix('<')?.strip_suffix('>')
}

/// `<>` の内側にないカンマで分割する
fn split_top_level(s: &str) -> Vec<&str> {
    let (mut depth, mut start, mut parts) = (0usize, 0, Vec::new());
    for (i, ch) in s.char_indices() {
        match ch {
            '<' => depth += 1,
            '>' => depth = depth.saturating_sub(1),
            ',' if depth == 0 => {
                parts.push(&s[start..i]);
                start = i + 1;
            }
            _ => {}
        }
    }
    parts.push(&s[start..]);
    parts
}
