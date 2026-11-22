//! Conjunto curado de gramáticas, compiladas no binário (D7, D9).
//!
//! Cada linguagem tem a gramática, a consulta de destaque e, quando houver, a
//! consulta de injeção. As consultas são compiladas uma vez por processo.

use std::sync::OnceLock;

use tree_sitter::{Language, Query};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum LanguageId {
    Rust,
    TypeScript,
    Swift,
    Markdown,
    /// Gramática de trechos inline do Markdown (ênfase, código, links). Só
    /// aparece como injeção dentro do Markdown.
    MarkdownInline,
}

impl LanguageId {
    pub const ALL_HOSTS: [LanguageId; 4] =
        [LanguageId::Rust, LanguageId::TypeScript, LanguageId::Markdown, LanguageId::Swift];

    pub fn name(self) -> &'static str {
        match self {
            LanguageId::Rust => "rust",
            LanguageId::TypeScript => "typescript",
            LanguageId::Swift => "swift",
            LanguageId::Markdown => "markdown",
            LanguageId::MarkdownInline => "markdown_inline",
        }
    }

    /// Nome usado no bloco de código do Markdown (` ```rust `) → linguagem.
    /// Linguagens fora do conjunto curado não são injetadas (D9: nada é
    /// carregado dinamicamente).
    pub fn from_injection_name(name: &str) -> Option<Self> {
        match name.trim().to_ascii_lowercase().as_str() {
            "rust" | "rs" => Some(LanguageId::Rust),
            "typescript" | "ts" => Some(LanguageId::TypeScript),
            "swift" => Some(LanguageId::Swift),
            "markdown_inline" => Some(LanguageId::MarkdownInline),
            _ => None,
        }
    }
}

/// Categorias de estilo. São o que atravessa a fronteira para a renderização
/// (um `u8` por span); a tabela categoria → cor fica no tema, no lado Swift.
#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum Style {
    Comment = 1,
    Keyword,
    String,
    Escape,
    Number,
    Constant,
    Type,
    Function,
    Variable,
    Parameter,
    Property,
    Operator,
    Punctuation,
    Attribute,
    Label,
    Heading,
    Code,
    Link,
    Emphasis,
    Strong,
}

impl Style {
    pub const COUNT: usize = 20;

    pub fn from_u8(value: u8) -> Option<Style> {
        if (1..=Self::COUNT as u8).contains(&value) {
            // SAFETY: `Style` é `repr(u8)` com discriminantes contíguos 1..=COUNT.
            Some(unsafe { std::mem::transmute::<u8, Style>(value) })
        } else {
            None
        }
    }

    /// Converte um nome de captura (`function.method`, `text.title`...) numa
    /// categoria. Nomes sem categoria (`spell`, `none`, `embedded`) não geram estilo.
    pub fn from_capture_name(name: &str) -> Option<Style> {
        let first = name.split('.').next().unwrap_or("");
        Some(match (first, name) {
            (_, "string.escape" | "escape" | "string.special" | "character.special") => {
                Style::Escape
            }
            (_, "variable.parameter") => Style::Parameter,
            (_, "variable.member") => Style::Property,
            (_, "text.title") => Style::Heading,
            (_, "text.literal") => Style::Code,
            (_, "text.uri" | "text.reference") => Style::Link,
            (_, "text.emphasis") => Style::Emphasis,
            (_, "text.strong") => Style::Strong,
            ("comment", _) => Style::Comment,
            ("keyword", _) => Style::Keyword,
            ("string" | "character", _) => Style::String,
            ("number" | "boolean", _) => Style::Number,
            ("constant", _) => Style::Constant,
            ("type" | "constructor", _) => Style::Type,
            ("function", _) => Style::Function,
            ("variable", _) => Style::Variable,
            ("property", _) => Style::Property,
            ("operator", _) => Style::Operator,
            ("punctuation", _) => Style::Punctuation,
            ("attribute", _) => Style::Attribute,
            ("label", _) => Style::Label,
            _ => return None,
        })
    }
}

pub struct LanguageConfig {
    pub id: LanguageId,
    pub language: Language,
    pub highlights: Query,
    /// Estilo de cada captura da consulta de destaque (índice = id da captura).
    pub capture_styles: Vec<Option<Style>>,
    pub injections: Option<InjectionConfig>,
}

pub struct InjectionConfig {
    pub query: Query,
    pub content_capture: u32,
    pub language_capture: Option<u32>,
}

fn build(id: LanguageId) -> LanguageConfig {
    let (language, highlights, injections): (Language, String, Option<&str>) = match id {
        LanguageId::Rust => {
            (tree_sitter_rust::LANGUAGE.into(), tree_sitter_rust::HIGHLIGHTS_QUERY.to_owned(), None)
        }
        // A consulta do TypeScript só cobre o que difere do JavaScript; o
        // destaque completo é TS + JS (mesma composição do CLI do Tree-sitter).
        LanguageId::TypeScript => (
            tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
            format!(
                "{}\n{}",
                tree_sitter_javascript::HIGHLIGHT_QUERY,
                tree_sitter_typescript::HIGHLIGHTS_QUERY
            ),
            None,
        ),
        LanguageId::Swift => (
            tree_sitter_swift::LANGUAGE.into(),
            tree_sitter_swift::HIGHLIGHTS_QUERY.to_owned(),
            None,
        ),
        LanguageId::Markdown => (
            tree_sitter_md::LANGUAGE.into(),
            tree_sitter_md::HIGHLIGHT_QUERY_BLOCK.to_owned(),
            Some(tree_sitter_md::INJECTION_QUERY_BLOCK),
        ),
        LanguageId::MarkdownInline => (
            tree_sitter_md::INLINE_LANGUAGE.into(),
            tree_sitter_md::HIGHLIGHT_QUERY_INLINE.to_owned(),
            None,
        ),
    };
    let highlights = Query::new(&language, &highlights)
        .unwrap_or_else(|error| panic!("consulta de destaque inválida ({}): {error}", id.name()));
    let capture_styles =
        highlights.capture_names().iter().map(|name| Style::from_capture_name(name)).collect();
    let injections = injections.map(|source| {
        let query = Query::new(&language, source)
            .unwrap_or_else(|error| panic!("consulta de injeção inválida ({}): {error}", id.name()));
        let content_capture = query
            .capture_index_for_name("injection.content")
            .expect("consulta de injeção sem @injection.content");
        let language_capture = query.capture_index_for_name("injection.language");
        InjectionConfig { query, content_capture, language_capture }
    });
    LanguageConfig { id, language, highlights, capture_styles, injections }
}

pub fn config(id: LanguageId) -> &'static LanguageConfig {
    static RUST: OnceLock<LanguageConfig> = OnceLock::new();
    static TYPESCRIPT: OnceLock<LanguageConfig> = OnceLock::new();
    static SWIFT: OnceLock<LanguageConfig> = OnceLock::new();
    static MARKDOWN: OnceLock<LanguageConfig> = OnceLock::new();
    static MARKDOWN_INLINE: OnceLock<LanguageConfig> = OnceLock::new();
    let cell = match id {
        LanguageId::Rust => &RUST,
        LanguageId::TypeScript => &TYPESCRIPT,
        LanguageId::Swift => &SWIFT,
        LanguageId::Markdown => &MARKDOWN,
        LanguageId::MarkdownInline => &MARKDOWN_INLINE,
    };
    cell.get_or_init(|| build(id))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn all_queries_compile_and_map_most_captures() {
        for id in [
            LanguageId::Rust,
            LanguageId::TypeScript,
            LanguageId::Swift,
            LanguageId::Markdown,
            LanguageId::MarkdownInline,
        ] {
            let config = config(id);
            let mapped = config.capture_styles.iter().filter(|s| s.is_some()).count();
            assert!(mapped > 0, "{}: nenhuma captura mapeada", id.name());
        }
    }

    #[test]
    fn style_round_trip() {
        for value in 1..=Style::COUNT as u8 {
            assert_eq!(Style::from_u8(value).unwrap() as u8, value);
        }
        assert!(Style::from_u8(0).is_none());
        assert!(Style::from_u8(Style::COUNT as u8 + 1).is_none());
    }
}
