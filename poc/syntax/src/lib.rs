//! PoC-4 — Tree-sitter e parsing incremental sobre snapshots da rope `crop`.
//!
//! Código **descartável** (fase 0). Pergunta: o parsing incremental em segundo
//! plano, a partir de um snapshot da rope, entrega destaque correto e sem
//! "piscar" dentro de um quadro, sem custo perceptível na thread principal?
//!
//! Módulos:
//! - `text`: documento sobre a rope, snapshots e leitura em pedaços pelo parser;
//! - `language`: gramáticas embutidas (Rust, TypeScript, Markdown, Swift);
//! - `policy`: orçamento de memória e degradação progressiva do destaque;
//! - `syntax`: árvores, injeções, reparse cancelável e destaque do viewport;
//! - `styles`: spans, deslocamento pela edição e empacotamento;
//! - `worker`: thread de parsing e estado de estilos da thread principal;
//! - `generator`: documentos e edições de teste.

pub mod generator;
pub mod language;
pub mod policy;
pub mod styles;
pub mod syntax;
pub mod text;
pub mod worker;
