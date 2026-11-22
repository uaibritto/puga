//! Núcleo do Orka (bloco 1): documento com abrir e salvar seguros.
//!
//! O texto vive numa rope `crop` (ADR 0001), encapsulada neste crate.

mod document;
pub mod sys;
pub mod text;

pub use document::{Document, DocumentInfo, Durability, OpenError, SaveError, SaveReport, SaveStage};
pub use text::{Encoding, LineEndings};
