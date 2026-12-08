//! 最大セット外の言語機能 `FEATURE_SQL_GRAPH_MEASURE_DDL` の wire 値を、起動時の自己診断で決める。
//!
//! 公開 API に機能名から wire 値を引く手段がない（vendor crate の `LanguageFeature` enum に無く、
//! エンジンも proto の enum 名を公開していない）ため、候補 ID を順に有効化し、measure 付きの
//! 最小の DDL が解析できた最初の ID を採用する。どれも効かなければ原因の分かるエラーで止める。
use std::fmt;
use std::sync::OnceLock;

/// 試す順の候補。
/// - 14126: 同梱エンジン（googlesql-wasm v0.4.0 / native-ffi-v0.1.3）での実測値。生成バインディングの
///   `FeatureSqlGraphMeasureDdl` とも一致
/// - 14125: 上流 options.proto の値（エンジン更新で揃う可能性がある）
pub const MEASURE_DDL_FEATURE_CANDIDATES: &[i32] = &[14126, 14125];

const FEATURE_NAME: &str = "FEATURE_SQL_GRAPH_MEASURE_DDL";

/// measure 付きの最小の DDL。この機能が無効だと MEASURE の箇所で解析エラーになる。
const PROBE_DDL: &str = "create property graph probe_graph node tables (probe_table key (x) properties (x, measure(sum(x)) as m))";

/// 自己診断の失敗。どの機能のどの ID を試し、エンジンが何と言ったかを持つ。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FeatureSelfCheckError {
    pub tried: Vec<i32>,
    pub last_error: String,
}

impl fmt::Display for FeatureSelfCheckError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "engine self-check failed: {FEATURE_NAME} could not be enabled with any candidate ID {:?} \
             (last engine error: {}). The bundled GoogleSQL engine may have changed its LanguageFeature \
             wire values; see README「エンジン更新時の手順」",
            self.tried, self.last_error
        )
    }
}

impl std::error::Error for FeatureSelfCheckError {}

/// 候補を順に試し、measure 付き DDL が解析できた最初の wire 値を返す。
pub fn resolve_measure_ddl_feature(candidates: &[i32]) -> Result<i32, FeatureSelfCheckError> {
    let mut last_error = String::from("no candidates");
    for &id in candidates {
        match probe(id) {
            Ok(()) => return Ok(id),
            Err(e) => last_error = e.to_string(),
        }
    }
    Err(FeatureSelfCheckError { tried: candidates.to_vec(), last_error })
}

/// 既定の候補での自己診断結果（プロセス内で 1 回だけ実行してキャッシュする）。
pub fn measure_ddl_feature() -> Result<i32, FeatureSelfCheckError> {
    static RESOLVED: OnceLock<Result<i32, FeatureSelfCheckError>> = OnceLock::new();
    RESOLVED.get_or_init(|| resolve_measure_ddl_feature(MEASURE_DDL_FEATURE_CANDIDATES)).clone()
}

fn probe(feature: i32) -> Result<(), googlesql::Error> {
    let catalog = googlesql::Catalog {
        tables: vec![googlesql::TableDef {
            name: "probe_table".into(),
            columns: vec![googlesql::ColumnDef { name: "x".into(), ty: googlesql::ColumnType::Int64 }],
        }],
        ..Default::default()
    };
    crate::new_module_with(&[feature])?.analyze_output_columns_in(PROBE_DDL, &catalog)?;
    Ok(())
}
