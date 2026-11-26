//! Núcleo do Puga (bloco 1): documento com abrir e salvar seguros.
//!
//! O texto vive numa rope `crop` (ADR 0001), encapsulada neste crate.

mod document;
mod edit;
mod indent;
mod lines;
mod position;
/// Bloco 8, P1: projeto (ADR 0006). Ainda sem fronteira nem app (P2 e P3).
pub mod project;
mod recovery;
mod search;
pub mod symbols;
pub mod syntax;
pub mod sys;
pub mod text;
mod viewport;

pub use document::{DiskStatus, Document, DocumentInfo, Durability, OpenError, SaveError, SaveReport, SaveStage};
pub use recovery::{RECOVERY_EXTENSION, RecoveredDocument, RecoveryError, RecoverySnapshot, is_recovery_temp, prepare_recovery_dir, read_recovery, recovery_path};
pub use indent::Indentation;
pub use edit::{EditError, EditResult, HISTORY_LIMIT_BYTES, Selection};
pub use position::{PositionError, Rounding};
pub use search::{ReplaceError, ReplaceSummary, SearchError, SearchQuery, SearchResults, SearchSnapshot};
pub use text::{Encoding, LineEndings, LineStats};
pub use viewport::{LineSlice, ViewLine, Viewport, ViewportError};
