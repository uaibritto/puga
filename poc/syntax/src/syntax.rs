//! Estado sintático de um documento: árvore da linguagem principal e camadas de
//! injeção (uma árvore por trecho injetado, como o `tree-sitter-highlight` faz
//! quando a consulta não pede `injection.combined`).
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

fn new_parser(id: LanguageId) -> Parser {
    let mut parser = Parser::new();
    parser.set_language(&config(id).language).expect("versão de ABI incompatível");
    parser
}

/// Reparse incremental lendo o snapshot em pedaços. `None` = cancelado.
fn parse_tree(
    parser: &mut Parser,
    snapshot: &Snapshot,
    old: Option<&Tree>,
    cancel: &mut dyn FnMut() -> bool,
) -> Option<Tree> {
    let mut reader = snapshot.reader();
    let mut progress = |_: &ParseState| {
        if cancel() { ControlFlow::Break(()) } else { ControlFlow::Continue(()) }
    };
    let options = ParseOptions::new().progress_callback(&mut progress);
    let tree =
        parser.parse_with_options(&mut |offset, _| reader.read(offset), old, Some(options));
    if tree.is_none() {
        // Cancelado: o parser guardou estado parcial para retomar a mesma
        // entrada, mas o texto vai mudar. Descarta; a árvore antiga (já
        // editada) continua válida como base do próximo reparse.
        parser.reset();
    }
    tree
}

fn incremental_injection(id: LanguageId) -> bool {
    id != LanguageId::MarkdownInline
}

/// Um trecho injetado (por exemplo, um bloco ```rust do Markdown) com a sua
/// própria árvore, restrita ao intervalo do trecho (`set_included_ranges`).
struct Injection {
    id: LanguageId,
    range: tree_sitter::Range,
    tree: Tree,
    /// Alguma edição tocou o trecho desde o último parse.
    dirty: bool,
    /// Quantas edições do registro (`SyntaxState::edit_log`, em contagem
    /// absoluta) já foram aplicadas à árvore. O `Tree::edit` das injeções é
    /// preguiçoso: com milhares de trechos, aplicá-lo em todos a cada tecla
    /// custava ~5,7 ms em 1 MiB de Markdown.
    applied: usize,
}

/// Aplica à árvore do trecho as edições do registro que ainda faltam.
fn catch_up(injection: &mut Injection, log: &[InputEdit], log_base: usize) {
    for edit in &log[injection.applied - log_base..] {
        injection.tree.edit(edit);
    }
    injection.applied = log_base + log.len();
}

#[derive(Clone, Copy, Debug, Default)]
pub struct ParseStats {
    pub host: Duration,
    pub injections: Duration,
    /// Trechos injetados existentes depois do parse.
    pub injection_layers: usize,
    /// Trechos injetados que precisaram de (re)parse.
    pub injection_reparsed: usize,
}

#[derive(Debug)]
pub enum ParseOutcome {
    Done(ParseStats),
    Cancelled,
}

pub struct SyntaxState {
    id: LanguageId,
    parser: Parser,
    tree: Option<Tree>,
    injection_parsers: HashMap<LanguageId, Parser>,
    /// Ordenadas pelo início, sem sobreposição.
    injections: Vec<Injection>,
    /// Edições ainda não aplicadas a todas as árvores injetadas.
    edit_log: Vec<InputEdit>,
    /// Número absoluto da primeira edição de `edit_log`.
    log_base: usize,
    /// Regiões (coordenadas atuais) onde a lista de injeções pode ter mudado
    /// desde a última vez que foi recalculada: trechos editados e intervalos que
    /// o reparse da linguagem principal reportou como alterados.
    pending_regions: Vec<Range<usize>>,
    /// A lista de injeções já foi calculada uma vez para o documento inteiro.
    injections_scanned: bool,
    cursor: QueryCursor,
}

impl SyntaxState {
    pub fn new(id: LanguageId) -> Self {
        Self {
            id,
            parser: new_parser(id),
            tree: None,
            injection_parsers: HashMap::new(),
            injections: Vec::new(),
            edit_log: Vec::new(),
            log_base: 0,
            pending_regions: Vec::new(),
            injections_scanned: false,
            cursor: QueryCursor::new(),
        }
    }

    pub fn language(&self) -> LanguageId {
        self.id
    }

    pub fn has_tree(&self) -> bool {
        self.tree.is_some()
    }

    /// Aplica a edição a todas as árvores (O(log n) cada). Deve ser chamada para
    /// cada edição, na ordem, antes do reparse.
    pub fn edit(&mut self, edit: &InputEdit) {
        if let Some(tree) = self.tree.as_mut() {
            tree.edit(edit);
        }
        let map = |position: usize| {
            if position >= edit.old_end_byte {
                position - edit.old_end_byte + edit.new_end_byte
            } else if position > edit.start_byte {
                edit.new_end_byte
            } else {
                position
            }
        };
        for injection in &mut self.injections {
            let range = &mut injection.range;
            if edit.start_byte <= range.end_byte && edit.old_end_byte >= range.start_byte {
                injection.dirty = true;
            }
            // Só os bytes importam: servem para reencontrar o trecho depois do
            // reparse. Os pontos (linha/coluna) vêm do nó novo.
            range.start_byte = map(range.start_byte);
            range.end_byte = map(range.end_byte);
        }
        if !self.injections.is_empty() {
            self.edit_log.push(*edit);
        }
        for region in &mut self.pending_regions {
            region.start = map(region.start);
            region.end = map(region.end).max(region.start);
        }
        self.pending_regions.push(edit.start_byte..edit.new_end_byte);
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
        let old = self.tree.take();
        match parse_tree(&mut self.parser, snapshot, old.as_ref(), cancel) {
            Some(tree) => {
                if let Some(old) = &old
                    && config(self.id).injections.is_some()
                {
                    self.pending_regions
                        .extend(old.changed_ranges(&tree).map(|range| range.start_byte..range.end_byte));
                }
                self.tree = Some(tree);
            }
            None => {
                self.tree = old;
                return ParseOutcome::Cancelled;
            }
        }
        let host = start.elapsed();
        let start = Instant::now();
        let Some(injection_reparsed) = self.parse_injections(snapshot, cancel) else {
            return ParseOutcome::Cancelled;
        };
        ParseOutcome::Done(ParseStats {
            host,
            injections: start.elapsed(),
            injection_layers: self.injections.len(),
            injection_reparsed,
        })
    }

    /// Atualiza os trechos injetados. Só as regiões alteradas desde o último
    /// cálculo são consultadas de novo (consulta de injeção limitada a elas); os
    /// trechos fora delas são mantidos como estão (já deslocados por
    /// `Tree::edit`). Dos trechos encontrados nas regiões, só os novos ou tocados
    /// por edições são reparseados.
    fn parse_injections(
        &mut self,
        snapshot: &Snapshot,
        cancel: &mut dyn FnMut() -> bool,
    ) -> Option<usize> {
        let host_config = config(self.id);
        let Some(injection) = host_config.injections.as_ref() else {
            self.pending_regions.clear();
            return Some(0);
        };
        let regions = if self.injections_scanned {
            merge_regions(std::mem::take(&mut self.pending_regions))
        } else {
            std::iter::once(0..snapshot.byte_len()).collect()
        };
        if regions.is_empty() {
            return Some(0);
        }
        // Cada região cresce até cobrir os trechos antigos que ela toca (e um
        // byte de folga de cada lado): um trecho substituído tem de ser
        // reencontrado pela consulta, mesmo que só a ponta dele tenha mudado.
        let len = snapshot.byte_len();
        let mut grown: Vec<Range<usize>> =
            regions.iter().map(|r| r.start.saturating_sub(1)..(r.end + 1).min(len)).collect();
        for layer in &self.injections {
            let range = layer.range.start_byte..layer.range.end_byte;
            if grown.iter().any(|r| range.start <= r.end && range.end >= r.start) {
                grown.push(range);
            }
        }
        let regions = merge_regions(grown);
        let tree = self.tree.as_ref().expect("árvore principal");
        let mut found: Vec<(LanguageId, tree_sitter::Range)> = Vec::new();
        let mut matched: Vec<Range<usize>> = Vec::new();
        let mut cursor = QueryCursor::new();
        for region in &regions {
            cursor.set_byte_range(region.clone());
            let mut matches =
                cursor.matches(&injection.query, tree.root_node(), snapshot.text_provider());
            while let Some(found_match) = matches.next() {
                let mut language = None;
                for property in injection.query.property_settings(found_match.pattern_index) {
                    if &*property.key == "injection.language" {
                        language =
                            property.value.as_deref().and_then(LanguageId::from_injection_name);
                    }
                }
                let mut content = None;
                for capture in found_match.captures() {
                    if Some(capture.index) == injection.language_capture {
                        let name = snapshot.slice_to_string(capture.node.byte_range());
                        language = LanguageId::from_injection_name(&name);
                    } else if capture.index == injection.content_capture {
                        content = Some(capture.node.range());
                    }
                }
                if let Some(range) = content {
                    // Conteúdo coberto por um padrão de injeção, mesmo que a
                    // linguagem não seja suportada (ex.: ```swxift): um trecho
                    // antigo nesse lugar deixa de valer.
                    matched.push(range.start_byte..range.end_byte);
                    if let Some(language) = language
                        && range.start_byte < range.end_byte
                    {
                        found.push((language, range));
                    }
                }
            }
        }
        found.sort_by_key(|(_, range)| range.start_byte);
        found.dedup_by(|b, a| b.1.start_byte < a.1.end_byte); // repetidos e sobreposições

        // Trechos antigos substituídos: os que tocam uma região alterada ou se
        // sobrepõem a um conteúdo casado agora pela consulta de injeção.
        let touches = |a: &tree_sitter::Range, start: usize, end: usize| {
            a.start_byte <= end && a.end_byte >= start
        };
        let replaced: Vec<bool> = self
            .injections
            .iter()
            .map(|layer| {
                regions.iter().any(|region| touches(&layer.range, region.start, region.end))
                    || matched.iter().any(|range| {
                        layer.range.start_byte < range.end && layer.range.end_byte > range.start
                    })
            })
            .collect();
        // Os trechos substituídos podem servir de base ou ser reaproveitados:
        // precisam estar em dia com as edições.
        for (layer, _) in self.injections.iter_mut().zip(&replaced).filter(|(_, r)| **r) {
            catch_up(layer, &self.edit_log, self.log_base);
        }
        let current = self.log_base + self.edit_log.len();
        let previous: HashMap<(LanguageId, usize), usize> = self
            .injections
            .iter()
            .enumerate()
            .filter(|(index, _)| replaced[*index])
            .map(|(index, layer)| ((layer.id, layer.range.start_byte), index))
            .collect();

        // Os trechos novos são montados à parte: se o parse for cancelado no meio,
        // a lista antiga e as regiões pendentes continuam valendo.
        let mut parsed = Vec::with_capacity(found.len());
        let mut reparsed = 0;
        for (id, range) in found {
            let old = previous.get(&(id, range.start_byte)).map(|&index| &self.injections[index]);
            if let Some(old) = old
                && !old.dirty
                && old.range.end_byte == range.end_byte
            {
                parsed.push(Injection {
                    id,
                    range,
                    tree: old.tree.clone(),
                    dirty: false,
                    applied: current,
                });
                continue;
            }
            let parser = self.injection_parsers.entry(id).or_insert_with(|| new_parser(id));
            parser.set_included_ranges(&[range]).expect("intervalo válido");
            // A árvore antiga só serve de base se o trecho é o mesmo (mesmo início
            // e fim depois do deslocamento). Se a cerca do bloco mudou, o trecho
            // é outro: parse do zero (o teste diferencial mostrou divergência ao
            // reaproveitar uma árvore com intervalo incluído diferente). A
            // gramática inline do Markdown é sempre parseada do zero (o scanner
            // externo dela diverge no modo incremental; trechos de um parágrafo).
            let base = old
                .filter(|old| incremental_injection(id) && old.range.end_byte == range.end_byte)
                .map(|old| &old.tree);
            let Some(tree) = parse_tree(parser, snapshot, base, cancel) else {
                self.pending_regions.extend(regions);
                return None;
            };
            reparsed += 1;
            parsed.push(Injection { id, range, tree, dirty: false, applied: current });
        }

        // Junta os trechos mantidos com os novos, em ordem de documento.
        let old = std::mem::take(&mut self.injections);
        let kept = old.into_iter().zip(replaced).filter(|(_, replaced)| !replaced).map(|(l, _)| l);
        let mut merged = Vec::with_capacity(parsed.len());
        let mut parsed = parsed.into_iter().peekable();
        for layer in kept {
            while parsed.peek().is_some_and(|p| p.range.start_byte < layer.range.start_byte) {
                merged.push(parsed.next().unwrap());
            }
            merged.push(layer);
        }
        merged.extend(parsed);
        self.injections = merged;
        self.injections_scanned = true;
        // Compacta o registro de vez em quando (custo amortizado).
        if self.edit_log.len() > 4096 {
            self.catch_up_all();
        }
        Some(reparsed)
    }

    /// Spans de estilo do intervalo `range` (normalmente o viewport). A consulta
    /// é limitada ao intervalo (`QueryCursor::set_byte_range`) e só os trechos
    /// injetados que tocam o intervalo são consultados, então o custo depende do
    /// tamanho do viewport, não do documento.
    pub fn highlight(&mut self, snapshot: &Snapshot, range: Range<usize>) -> Vec<StyleSpan> {
        let mut captures: Vec<Capture> = Vec::new();
        let first = self.injections.partition_point(|layer| layer.range.end_byte <= range.start);
        let count = self.injections[first..]
            .iter()
            .take_while(|layer| layer.range.start_byte < range.end)
            .count();
        for layer in &mut self.injections[first..first + count] {
            catch_up(layer, &self.edit_log, self.log_base);
        }
        let visible = self.injections[first..]
            .iter()
            .take_while(|layer| layer.range.start_byte < range.end)
            .map(|layer| (layer.id, &layer.tree, 1u8));
        let trees = self.tree.as_ref().map(|tree| (self.id, tree, 0u8)).into_iter().chain(visible);
        for (id, tree, depth) in trees {
            let language = config(id);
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
    pub fn dump(&mut self) -> String {
        self.catch_up_all();
        let mut out = String::new();
        dump_tree(&mut out, self.id.name(), self.tree.as_ref());
        for injection in &self.injections {
            let label = format!(
                "{} {}..{}",
                injection.id.name(),
                injection.range.start_byte,
                injection.range.end_byte
            );
            dump_tree(&mut out, &label, Some(&injection.tree));
        }
        out
    }

    pub fn sexp(&self) -> String {
        self.tree.as_ref().map(|tree| tree.root_node().to_sexp()).unwrap_or_default()
    }

    pub fn host_has_error(&self) -> bool {
        self.tree.as_ref().is_some_and(|tree| tree.root_node().has_error())
    }

    /// Aplica todas as edições pendentes a todas as árvores injetadas.
    fn catch_up_all(&mut self) {
        for layer in &mut self.injections {
            catch_up(layer, &self.edit_log, self.log_base);
        }
        self.log_base += self.edit_log.len();
        self.edit_log.clear();
    }

    /// Fração dos bytes do documento que a gramática **não reconheceu**: bytes
    /// dentro de nós ERROR que não pertencem a nenhum nó nomeado filho. A
    /// recuperação de erro do Tree-sitter às vezes embrulha o arquivo inteiro num
    /// ERROR por causa de um único erro de digitação, mas os itens lá dentro
    /// continuam reconhecidos (e destacados); só os bytes soltos contam.
    /// 0 sem árvore ou sem erro. Pilha explícita (sem recursão).
    pub fn error_fraction(&self) -> f64 {
        let Some(tree) = self.tree.as_ref() else { return 0.0 };
        let root = tree.root_node();
        let total = root.byte_range().len();
        if total == 0 || !root.has_error() {
            return 0.0;
        }
        let mut unrecognized = 0usize;
        let mut stack = vec![root];
        let mut cursor = root.walk();
        while let Some(node) = stack.pop() {
            let error = node.is_error();
            let mut named = 0usize;
            for child in node.children(&mut cursor) {
                if child.is_named() {
                    named += child.byte_range().len();
                }
                if child.has_error() && (child.is_named() || !error) {
                    stack.push(child);
                }
            }
            if error {
                unrecognized += node.byte_range().len().saturating_sub(named);
            }
        }
        unrecognized.min(total) as f64 / total as f64
    }

    /// Alguma árvore (principal ou injetada) contém ERROR ou MISSING.
    pub fn any_error(&self) -> bool {
        self.host_has_error()
            || self.injections.iter().any(|injection| injection.tree.root_node().has_error())
    }

    pub fn injection_layer_count(&self) -> usize {
        self.injections.len()
    }
}

/// Ordena e funde regiões que se tocam.
fn merge_regions(mut regions: Vec<Range<usize>>) -> Vec<Range<usize>> {
    regions.sort_by_key(|region| region.start);
    let mut merged: Vec<Range<usize>> = Vec::with_capacity(regions.len());
    for region in regions {
        match merged.last_mut() {
            Some(last) if region.start <= last.end => last.end = last.end.max(region.end),
            _ => merged.push(region),
        }
    }
    merged
}

fn dump_tree(out: &mut String, label: &str, tree: Option<&Tree>) {
    use std::fmt::Write;
    let Some(tree) = tree else { return };
    let error = if tree.root_node().has_error() { " (com erro)" } else { "" };
    let _ = writeln!(out, "# {label}{error}");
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
