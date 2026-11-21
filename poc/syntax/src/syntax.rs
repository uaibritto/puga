//! Estado sintático de um documento: árvore da linguagem principal e camadas de
//! injeção (uma por linguagem injetada, com intervalos incluídos combinados).
//!
//! Vive inteiro na thread de segundo plano. A thread principal nunca toca numa
//! árvore: só envia edições e snapshots e recebe spans prontos.

use std::collections::HashMap;
use std::ops::{ControlFlow, Range};
use std::time::{Duration, Instant};

use streaming_iterator::StreamingIterator;
use tree_sitter::{InputEdit, ParseOptions, ParseState, Parser, QueryCursor, Tree};

use crate::language::{LanguageId, Style, config};
use crate::styles::StyleSpan;
use crate::text::Snapshot;

/// Uma árvore com seu parser. Para injeções, `ranges` são os intervalos do
/// documento que o parser enxerga (`set_included_ranges`).
struct Layer {
    id: LanguageId,
    parser: Parser,
    tree: Option<Tree>,
    ranges: Vec<tree_sitter::Range>,
}

impl Layer {
    fn new(id: LanguageId) -> Self {
        let mut parser = Parser::new();
        parser.set_language(&config(id).language).expect("versão de ABI incompatível");
        Self { id, parser, tree: None, ranges: Vec::new() }
    }

    /// Reparse incremental lendo o snapshot em pedaços. `None` = cancelado.
    fn parse(&mut self, snapshot: &Snapshot, cancel: &mut dyn FnMut() -> bool) -> Option<()> {
        let mut reader = snapshot.reader();
        let mut progress = |_: &ParseState| {
            if cancel() { ControlFlow::Break(()) } else { ControlFlow::Continue(()) }
        };
        let options = ParseOptions::new().progress_callback(&mut progress);
        let tree = self.parser.parse_with_options(
            &mut |offset, _| reader.read(offset),
            self.tree.as_ref(),
            Some(options),
        );
        match tree {
            Some(tree) => {
                self.tree = Some(tree);
                Some(())
            }
            None => {
                // Cancelado: o parser guardou estado parcial para retomar a mesma
                // entrada, mas o texto vai mudar. Descarta; a árvore antiga (já
                // editada) continua válida como base do próximo reparse.
                self.parser.reset();
                None
            }
        }
    }
}

#[derive(Clone, Copy, Debug, Default)]
pub struct ParseStats {
    pub host: Duration,
    pub injections: Duration,
    pub injection_ranges: usize,
}

#[derive(Debug)]
pub enum ParseOutcome {
    Done(ParseStats),
    Cancelled,
}

pub struct SyntaxState {
    host: Layer,
    injections: Vec<Layer>,
    cursor: QueryCursor,
}

impl SyntaxState {
    pub fn new(id: LanguageId) -> Self {
        Self { host: Layer::new(id), injections: Vec::new(), cursor: QueryCursor::new() }
    }

    pub fn language(&self) -> LanguageId {
        self.host.id
    }

    pub fn has_tree(&self) -> bool {
        self.host.tree.is_some()
    }

    /// Aplica a edição a todas as árvores (O(log n) cada). Deve ser chamada para
    /// cada edição, na ordem, antes do reparse.
    pub fn edit(&mut self, edit: &InputEdit) {
        if let Some(tree) = self.host.tree.as_mut() {
            tree.edit(edit);
        }
        for layer in &mut self.injections {
            if let Some(tree) = layer.tree.as_mut() {
                tree.edit(edit);
            }
        }
    }

    pub fn parse(&mut self, snapshot: &Snapshot) -> ParseStats {
        match self.parse_cancellable(snapshot, &mut || false) {
            ParseOutcome::Done(stats) => stats,
            ParseOutcome::Cancelled => unreachable!("parse sem cancelamento"),
        }
    }

    /// Reparse incremental da linguagem principal e das injeções. `cancel` é
    /// consultado periodicamente pelo Tree-sitter; se devolver `true`, o trabalho
    /// é abandonado e as árvores antigas continuam como base do próximo reparse.
    pub fn parse_cancellable(
        &mut self,
        snapshot: &Snapshot,
        cancel: &mut dyn FnMut() -> bool,
    ) -> ParseOutcome {
        let start = Instant::now();
        if self.host.parse(snapshot, cancel).is_none() {
            return ParseOutcome::Cancelled;
        }
        let host = start.elapsed();
        let start = Instant::now();
        let injection_ranges = match self.parse_injections(snapshot, cancel) {
            Some(count) => count,
            None => return ParseOutcome::Cancelled,
        };
        ParseOutcome::Done(ParseStats { host, injections: start.elapsed(), injection_ranges })
    }

    fn parse_injections(
        &mut self,
        snapshot: &Snapshot,
        cancel: &mut dyn FnMut() -> bool,
    ) -> Option<usize> {
        let host_config = config(self.host.id);
        let Some(injection) = host_config.injections.as_ref() else {
            return Some(0);
        };
        let tree = self.host.tree.as_ref().expect("árvore principal");
        // Intervalos por linguagem injetada, em ordem de documento.
        let mut by_language: HashMap<LanguageId, Vec<tree_sitter::Range>> = HashMap::new();
        let mut cursor = QueryCursor::new();
        let mut matches =
            cursor.matches(&injection.query, tree.root_node(), snapshot.text_provider());
        while let Some(found) = matches.next() {
            let mut language = None;
            for property in injection.query.property_settings(found.pattern_index) {
                if &*property.key == "injection.language" {
                    language = property.value.as_deref().and_then(LanguageId::from_injection_name);
                }
            }
            let mut content = None;
            for capture in found.captures() {
                if Some(capture.index) == injection.language_capture {
                    let name = snapshot.slice_to_string(capture.node.byte_range());
                    language = LanguageId::from_injection_name(&name);
                } else if capture.index == injection.content_capture {
                    content = Some(capture.node.range());
                }
            }
            if let (Some(language), Some(range)) = (language, content)
                && range.start_byte < range.end_byte
            {
                by_language.entry(language).or_default().push(range);
            }
        }
        let mut total = 0;
        // Camadas sem intervalos ficam sem árvore (intervalos vazios fariam o
        // parser ler o documento inteiro).
        for layer in &mut self.injections {
            if !by_language.contains_key(&layer.id) {
                layer.tree = None;
                layer.ranges.clear();
            }
        }
        let mut languages: Vec<_> = by_language.into_iter().collect();
        languages.sort_by_key(|(id, _)| id.name());
        for (id, mut ranges) in languages {
            ranges.sort_by_key(|range| range.start_byte);
            ranges.dedup_by(|b, a| b.start_byte < a.end_byte); // remove sobreposições
            total += ranges.len();
            let index = match self.injections.iter().position(|layer| layer.id == id) {
                Some(index) => index,
                None => {
                    self.injections.push(Layer::new(id));
                    self.injections.len() - 1
                }
            };
            let layer = &mut self.injections[index];
            if layer.ranges != ranges {
                layer.parser.set_included_ranges(&ranges).expect("intervalos ordenados");
                layer.ranges = ranges;
            }
            layer.parse(snapshot, cancel)?;
        }
        Some(total)
    }

    /// Spans de estilo do intervalo `range` (normalmente o viewport). A consulta
    /// é limitada ao intervalo (`QueryCursor::set_byte_range`), então o custo
    /// depende do tamanho do viewport, não do documento.
    pub fn highlight(&mut self, snapshot: &Snapshot, range: Range<usize>) -> Vec<StyleSpan> {
        let mut captures: Vec<Capture> = Vec::new();
        let layers = std::iter::once((&self.host, 0u8))
            .chain(self.injections.iter().map(|layer| (layer, 1u8)));
        for (layer, depth) in layers {
            let Some(tree) = layer.tree.as_ref() else { continue };
            let language = config(layer.id);
            self.cursor.set_byte_range(range.clone());
            let mut found =
                self.cursor.captures(&language.highlights, tree.root_node(), snapshot.text_provider());
            while let Some((query_match, index)) = found.next() {
                let capture = query_match.captures()[*index];
                let Some(style) = language.capture_styles[capture.index as usize] else { continue };
                let node_range = capture.node.byte_range();
                if node_range.end <= range.start || node_range.start >= range.end || node_range.is_empty()
                {
                    continue;
                }
                captures.push(Capture {
                    start: node_range.start,
                    end: node_range.end,
                    depth,
                    pattern: query_match.pattern_index as u32,
                    style,
                });
            }
        }
        resolve_captures(captures, range)
    }

    /// Dump estrutural de todas as árvores: tipo, intervalo de bytes e marcas de
    /// erro de cada nó. Mais estrito que a S-expression (que omite posições).
    pub fn dump(&self) -> String {
        let mut out = String::new();
        dump_tree(&mut out, self.host.id, self.host.tree.as_ref());
        let mut layers: Vec<&Layer> = self.injections.iter().filter(|l| l.tree.is_some()).collect();
        layers.sort_by_key(|layer| layer.id.name());
        for layer in layers {
            dump_tree(&mut out, layer.id, layer.tree.as_ref());
        }
        out
    }

    pub fn sexp(&self) -> String {
        self.host.tree.as_ref().map(|tree| tree.root_node().to_sexp()).unwrap_or_default()
    }

    pub fn host_has_error(&self) -> bool {
        self.host.tree.as_ref().is_some_and(|tree| tree.root_node().has_error())
    }

    pub fn injection_layer_count(&self) -> usize {
        self.injections.iter().filter(|layer| layer.tree.is_some()).count()
    }
}

fn dump_tree(out: &mut String, id: LanguageId, tree: Option<&Tree>) {
    use std::fmt::Write;
    let Some(tree) = tree else { return };
    let _ = writeln!(out, "# {}", id.name());
    let mut cursor = tree.walk();
    let mut depth = 0usize;
    loop {
        let node = cursor.node();
        let _ = writeln!(
            out,
            "{:indent$}{}{} {}..{}{}",
            "",
            if node.is_named() { "" } else { "'" },
            node.kind(),
            node.start_byte(),
            node.end_byte(),
            if node.is_missing() {
                " MISSING"
            } else if node.is_error() {
                " ERROR"
            } else {
                ""
            },
            indent = depth.min(200)
        );
        if cursor.goto_first_child() {
            depth += 1;
            continue;
        }
        loop {
            if cursor.goto_next_sibling() {
                break;
            }
            if !cursor.goto_parent() {
                return;
            }
            depth -= 1;
        }
    }
}

struct Capture {
    start: usize,
    end: usize,
    depth: u8,
    pattern: u32,
    style: Style,
}

/// Resolve capturas sobrepostas em spans planos, com a mesma precedência do
/// `tree-sitter-highlight` 0.27:
/// - nó interno vence o externo;
/// - para o mesmo nó, o padrão **posterior** na consulta vence;
/// - camada de injeção vence a linguagem principal no mesmo intervalo.
fn resolve_captures(mut captures: Vec<Capture>, range: Range<usize>) -> Vec<StyleSpan> {
    if captures.is_empty() {
        return Vec::new();
    }
    captures.sort_unstable_by(|a, b| {
        a.start
            .cmp(&b.start)
            .then(b.end.cmp(&a.end))
            .then(a.depth.cmp(&b.depth))
            .then(a.pattern.cmp(&b.pattern))
    });
    let base = range.start;
    let mut paint = vec![0u8; range.len()];
    for capture in &captures {
        let start = capture.start.max(range.start) - base;
        let end = capture.end.min(range.end) - base;
        paint[start..end].fill(capture.style as u8);
    }
    let mut spans = Vec::new();
    let mut index = 0;
    while index < paint.len() {
        let value = paint[index];
        let run_start = index;
        while index < paint.len() && paint[index] == value {
            index += 1;
        }
        if let Some(style) = Style::from_u8(value) {
            spans.push(StyleSpan { start: base + run_start, end: base + index, style });
        }
    }
    spans
}
