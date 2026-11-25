//! Símbolos do documento (bloco 7): as definições de um arquivo Rust, em ordem e com
//! a hierarquia (métodos dentro do `impl`, itens dentro do `mod`), para a navegação.
//!
//! - As definições vêm da consulta oficial de símbolos da gramática
//!   (`tree_sitter_rust::TAGS_QUERY`), rodada sobre a árvore incremental do destaque
//!   (ADR 0004). As referências da consulta são ignoradas.
//! - O tipo de cada símbolo é decidido pela posição real na árvore, e não pelo nome da
//!   captura: a consulta marca como método qualquer função dentro de um bloco de
//!   declarações, inclusive as de um `mod m { … }`, que não são métodos. Uma mesma
//!   função capturada como método e como função aparece uma vez só.
//! - Os blocos `impl` entram como contêineres ("impl Trait for Tipo") quando contêm
//!   definições, inclusive com tipos genéricos, que a consulta oficial não captura.
//! - Só lê a árvore e o texto; nada é executado.

use std::collections::HashSet;
use std::ops::Range;
use std::sync::OnceLock;

use crop::Rope;
use tree_sitter::{Node, Query, QueryCursor, StreamingIterator, Tree};

use crate::syntax::{SyntaxLanguage, language_of};

/// Tipo de um símbolo. Valores estáveis (atravessam a fronteira como `u8`).
#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum SymbolKind {
    Function = 1,
    Method,
    Struct,
    Enum,
    Union,
    TypeAlias,
    Trait,
    Module,
    Macro,
    Impl,
}

/// Um símbolo do documento. Posições em bytes do texto.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Symbol {
    pub kind: SymbolKind,
    /// Nível na hierarquia (0 = no topo do arquivo).
    pub depth: u32,
    /// Nome mostrado (o identificador, ou "impl Trait for Tipo"), numa linha só.
    pub label: String,
    /// Trecho da definição inteira.
    pub range: Range<usize>,
    /// Trecho do nome (onde o cursor vai).
    pub name_range: Range<usize>,
    /// Linha do nome (a partir de 0), como a numeração do editor.
    pub line: u32,
}

/// Maior rótulo mostrado (caracteres); o resto vira "…".
const LABEL_MAX: usize = 200;

fn tags_query(language: SyntaxLanguage) -> &'static Query {
    static RUST: OnceLock<Query> = OnceLock::new();
    match language {
        SyntaxLanguage::Rust => RUST.get_or_init(|| definitions_only(Query::new(&language_of(language), tree_sitter_rust::TAGS_QUERY).expect("consulta de símbolos do Rust"), tree_sitter_rust::TAGS_QUERY)),
    }
}

/// A consulta oficial, sem os padrões de referência (chamadas e `impl` como
/// referência): o Puga só usa as definições, e procurar cada chamada do arquivo era a
/// maior parte do custo. A consulta continua sendo a oficial, sem nenhum padrão novo.
fn definitions_only(mut query: Query, source: &str) -> Query {
    for i in 0..query.pattern_count() {
        let text = source.get(query.start_byte_for_pattern(i)..query.end_byte_for_pattern(i)).unwrap_or("");
        if text.contains("@reference.") {
            query.disable_pattern(i);
        }
    }
    query
}

/// Texto de um trecho, ajustado a limites de caractere.
fn text(rope: &Rope, range: Range<usize>) -> String {
    let len = rope.byte_len();
    let mut a = range.start.min(len);
    while !rope.is_char_boundary(a) {
        a -= 1;
    }
    let mut b = range.end.clamp(a, len);
    while !rope.is_char_boundary(b) {
        b += 1;
    }
    rope.byte_slice(a..b).to_string()
}

/// Rótulo numa linha só: espaços e quebras viram um espaço; limite de tamanho.
fn one_line(s: &str) -> String {
    let mut out = String::with_capacity(s.len().min(LABEL_MAX * 4));
    let mut space = false;
    let mut count = 0;
    for c in s.chars() {
        if c.is_whitespace() || c.is_control() {
            space = !out.is_empty();
            continue;
        }
        if space {
            out.push(' ');
            count += 1;
            space = false;
        }
        if count >= LABEL_MAX {
            out.push('…');
            break;
        }
        out.push(c);
        count += 1;
    }
    out
}

/// Tipo pela posição na árvore; `None` para nós que não são definições.
fn kind_of(node: Node) -> Option<SymbolKind> {
    Some(match node.kind() {
        "struct_item" => SymbolKind::Struct,
        "enum_item" => SymbolKind::Enum,
        "union_item" => SymbolKind::Union,
        "type_item" => SymbolKind::TypeAlias,
        "trait_item" => SymbolKind::Trait,
        "mod_item" => SymbolKind::Module,
        "macro_definition" => SymbolKind::Macro,
        "function_item" => {
            // Método só dentro do corpo de um `impl` ou de um `trait`.
            let owner = node.parent().filter(|p| p.kind() == "declaration_list").and_then(|p| p.parent());
            match owner.map(|o| o.kind()) {
                Some("impl_item" | "trait_item") => SymbolKind::Method,
                _ => SymbolKind::Function,
            }
        }
        _ => return None,
    })
}

/// Contêiner `impl` de uma definição: o rótulo vem dos campos `trait` e `type`.
fn impl_symbol(node: Node, rope: &Rope) -> Option<Symbol> {
    let ty = node.child_by_field_name("type")?;
    let label = match node.child_by_field_name("trait") {
        Some(tr) => format!("impl {} for {}", one_line(&text(rope, tr.byte_range())), one_line(&text(rope, ty.byte_range()))),
        None => format!("impl {}", one_line(&text(rope, ty.byte_range()))),
    };
    Some(Symbol { kind: SymbolKind::Impl, depth: 0, label: one_line(&label), range: node.byte_range(), name_range: ty.byte_range(), line: 0 })
}

/// Símbolos do documento, em ordem e com a hierarquia.
///
/// Percorre a árvore uma vez, procurando os mesmos nós de definição e o mesmo campo
/// `name` que a consulta oficial de símbolos usa. Medido: a consulta, sozinha, custava
/// ~32 ms num arquivo de 1 MiB, por passar o mecanismo de consultas em todos os nós. A
/// consulta oficial continua sendo a referência: os testes comparam as duas formas
/// (`document_symbols_by_query`) em arquivos reais e em entradas aleatórias.
pub fn document_symbols(tree: &Tree, rope: &Rope, _language: SyntaxLanguage) -> Vec<Symbol> {
    let mut out: Vec<Symbol> = Vec::new();
    let mut impls: HashSet<(usize, usize)> = HashSet::new();
    let mut cursor = tree.walk();
    loop {
        let node = cursor.node();
        if let Some(kind) = kind_of(node)
            && let Some(name) = node.child_by_field_name("name")
            && name_matches(node, name)
        {
            push_definition(&mut out, &mut impls, rope, node, name, kind);
        }
        if cursor.goto_first_child() {
            continue;
        }
        loop {
            if cursor.goto_next_sibling() {
                break;
            }
            if !cursor.goto_parent() {
                return finish(out, rope);
            }
        }
    }
}

/// O tipo do nó do nome que a consulta oficial exige para cada definição.
fn name_matches(def: Node, name: Node) -> bool {
    match def.kind() {
        "struct_item" | "enum_item" | "union_item" | "type_item" | "trait_item" => name.kind() == "type_identifier",
        "function_item" | "mod_item" | "macro_definition" => name.kind() == "identifier",
        _ => false,
    }
}

fn push_definition(out: &mut Vec<Symbol>, impls: &mut HashSet<(usize, usize)>, rope: &Rope, def: Node, name: Node, kind: SymbolKind) {
    // Contêiner `impl` mais próximo, se houver.
    let mut up = def.parent();
    while let Some(p) = up {
        if p.kind() == "impl_item" {
            if impls.insert((p.start_byte(), p.end_byte()))
                && let Some(s) = impl_symbol(p, rope)
            {
                out.push(s);
            }
            break;
        }
        up = p.parent();
    }
    let label = one_line(&text(rope, name.byte_range()));
    if !label.is_empty() {
        out.push(Symbol { kind, depth: 0, label, range: def.byte_range(), name_range: name.byte_range(), line: 0 });
    }
}

/// Ordem do arquivo (um contêiner antes do que ele contém), nível pela contenção e
/// linha do nome.
fn finish(mut out: Vec<Symbol>, rope: &Rope) -> Vec<Symbol> {
    out.sort_by(|a, b| a.range.start.cmp(&b.range.start).then(b.range.end.cmp(&a.range.end)));
    let mut stack: Vec<usize> = Vec::new();
    for s in &mut out {
        while stack.last().is_some_and(|&end| end <= s.range.start) {
            stack.pop();
        }
        s.depth = stack.len() as u32;
        stack.push(s.range.end);
        s.line = rope.line_of_byte(s.name_range.start.min(rope.byte_len())) as u32;
    }
    out
}

/// Referência dos testes: os mesmos símbolos, pela consulta oficial de símbolos
/// (`tree_sitter_rust::TAGS_QUERY`, só as definições).
#[doc(hidden)]
pub fn document_symbols_by_query(tree: &Tree, rope: &Rope, language: SyntaxLanguage) -> Vec<Symbol> {
    let query = tags_query(language);
    let names = query.capture_names();
    let name_index = names.iter().position(|n| *n == "name");
    let mut cursor = QueryCursor::new();
    let mut seen: HashSet<(usize, usize, u16)> = HashSet::new();
    let mut impls: HashSet<(usize, usize)> = HashSet::new();
    let mut out: Vec<Symbol> = Vec::new();
    let mut matches = cursor.matches(query, tree.root_node(), crate::syntax::RopeText::new(rope));
    while let Some(m) = matches.next() {
        let mut def: Option<Node> = None;
        let mut name: Option<Node> = None;
        for c in m.captures() {
            let cap = names[c.index as usize];
            if cap.starts_with("definition.") {
                def = Some(c.node);
            } else if Some(c.index as usize) == name_index {
                name = Some(c.node);
            }
        }
        let (Some(def), Some(name)) = (def, name) else { continue };
        let Some(kind) = kind_of(def) else { continue };
        if !seen.insert((def.start_byte(), def.end_byte(), def.kind_id())) {
            continue;
        }
        push_definition(&mut out, &mut impls, rope, def, name, kind);
    }
    finish(out, rope)
}
