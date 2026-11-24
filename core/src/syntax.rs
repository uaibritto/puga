//! Destaque de sintaxe (bloco 6, ADR 0004), primeira linguagem: Rust.
//!
//! Três etapas separadas (ADR 0004, §2.2):
//! - **edição**, na thread principal: o documento registra cada edição como um
//!   `InputEdit` e desloca os estilos exibidos; um pedido (`SyntaxRequest`) leva uma
//!   cópia instantânea da rope (O(1), ADR 0001), a revisão e as edições desde o
//!   pedido anterior;
//! - **parsing**, num `Highlighter` usado só por uma fila de segundo plano: aplica as
//!   edições à árvore, faz o reparse lendo a cópia em pedaços (sem copiar o
//!   documento) e consulta os estilos do trecho pedido;
//! - **apresentação**, na thread principal: o documento aceita só resultados mais
//!   novos que o exibido, desloca-os pelas edições feitas depois deles e converte
//!   para UTF-16 por linha visível, em quádruplas `[linha, início16, comprimento16,
//!   estilo]` (ADR 0004, §3).
//!
//! A tecla nunca espera pelo parser: a thread principal não toca na árvore nem trava
//! nada que o parser segure.
//!
//! Modos (ADR 0004, §2.5; parâmetros da §4): completo até o orçamento de memória do
//! código (192 MiB ÷ 47 ≈ 4,1 MiB), com histerese de 10%; acima dele, desligado (o
//! modo janela fica para depois deste bloco); desligado também se o primeiro parse
//! não reconhece mais da metade dos bytes.

use std::ops::{ControlFlow, Range};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use crop::Rope;
use crop::iter::Chunks;
use tree_sitter::{InputEdit, Language, Node, ParseOptions, ParseState, Parser, Point, Query, QueryCursor, StreamingIterator, TextProvider, Tree};

use crate::Document;

/// Categorias de estilo: o que atravessa a fronteira (um `u8` por trecho). A tabela
/// categoria → cor fica no lado Swift. Valores estáveis (os mesmos da PoC-4).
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
}

impl Style {
    /// Categoria de um nome de captura (`function.method`, `string.escape`...).
    /// Nomes sem categoria não geram estilo.
    fn from_capture_name(name: &str) -> Option<Style> {
        let first = name.split('.').next().unwrap_or("");
        Some(match (first, name) {
            (_, "string.escape" | "escape" | "string.special" | "character.special") => Style::Escape,
            (_, "variable.parameter") => Style::Parameter,
            (_, "variable.member") => Style::Property,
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

/// Linguagens com gramática embutida.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SyntaxLanguage {
    Rust,
}

impl SyntaxLanguage {
    /// Linguagem pela extensão do arquivo (`.rs`).
    pub fn from_path(path: &std::path::Path) -> Option<SyntaxLanguage> {
        match path.extension().and_then(|e| e.to_str()) {
            Some("rs") => Some(SyntaxLanguage::Rust),
            _ => None,
        }
    }
}

struct LanguageConfig {
    language: Language,
    highlights: Query,
    /// Estilo de cada captura da consulta (índice = id da captura).
    capture_styles: Vec<Option<Style>>,
}

fn config(language: SyntaxLanguage) -> &'static LanguageConfig {
    static RUST: OnceLock<LanguageConfig> = OnceLock::new();
    match language {
        SyntaxLanguage::Rust => RUST.get_or_init(|| {
            let language: Language = tree_sitter_rust::LANGUAGE.into();
            let highlights = Query::new(&language, tree_sitter_rust::HIGHLIGHTS_QUERY).expect("consulta de destaque do Rust");
            let capture_styles = highlights.capture_names().iter().map(|n| Style::from_capture_name(n)).collect();
            LanguageConfig { language, highlights, capture_styles }
        }),
    }
}

/// Modo de destaque do documento (a renderização avisa quando está degradado).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HighlightMode {
    /// Árvore incremental do arquivo inteiro.
    Complete,
    /// Arquivo acima do orçamento do modo completo (o modo janela ainda não existe).
    OffTooLarge,
    /// O primeiro parse não reconheceu mais da metade dos bytes: desligado até reabrir.
    OffUnrecognized,
}

/// Orçamento do modo completo em código: pico de 192 MiB por documento ÷ fator 47.
pub const COMPLETE_LIMIT_BYTES: usize = (192 << 20) / 47;
/// Histerese da troca de modo (10%).
const HYSTERESIS: f64 = 0.10;
/// Fração de bytes não reconhecidos no primeiro parse acima da qual o destaque desliga.
const UNRECOGNIZED_LIMIT: f64 = 0.5;
/// Cancelamento: só depois deste tempo de trabalho, e no máximo `MAX_CANCELS` seguidos.
const CANCEL_AFTER: Duration = Duration::from_millis(8);
const MAX_CANCELS: u32 = 2;
/// Atualização destrutiva: perda de mais da metade dos bytes com estilo (mínimo de 64)
/// num resultado de árvore com erro; desiste depois de 3 proteções seguidas.
const GUARD_MIN_BYTES: u64 = 64;
const GUARD_MAX: u32 = 3;

/// Trecho de bytes com uma categoria. Os trechos de um resultado são ordenados e não
/// se sobrepõem.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StyleSpan {
    pub start: usize,
    pub end: usize,
    pub style: Style,
}

/// Pedido de destaque: tudo o que o parser precisa, sem tocar no documento.
pub struct SyntaxRequest {
    rope: Rope,
    revision: u64,
    /// Número do pedido (crescente): ordena os resultados, inclusive os de mesma
    /// revisão (rolagem sem edição).
    seq: u64,
    /// Edições desde o pedido anterior, em ordem (já aplicadas à `rope`).
    edits: Vec<InputEdit>,
    /// O texto mudou de um jeito que não vira `InputEdit`: parse do zero.
    reset: bool,
    /// Trecho a destacar (bytes), normalmente o viewport com folga.
    range: Range<usize>,
    language: SyntaxLanguage,
    /// Um pedido mais novo já existe.
    superseded: Arc<AtomicBool>,
}

impl SyntaxRequest {
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn is_superseded(&self) -> bool {
        self.superseded.load(Ordering::Relaxed)
    }
}

/// Resultado de um pedido, para a thread principal.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyntaxResult {
    pub revision: u64,
    pub seq: u64,
    pub range: Range<usize>,
    pub spans: Vec<StyleSpan>,
    pub mode: HighlightMode,
    /// A árvore tem nós de erro (para a proteção contra atualização destrutiva).
    pub has_error: bool,
    /// Tempo do reparse e da consulta (instrumentação).
    pub parse_time: Duration,
    pub query_time: Duration,
}

/// Parser e árvore de um documento. Vive na fila de segundo plano.
pub struct Highlighter {
    language: SyntaxLanguage,
    parser: Parser,
    tree: Option<Tree>,
    cursor: QueryCursor,
    mode: HighlightMode,
    parsed_once: bool,
    cancels_in_row: u32,
}

impl Highlighter {
    pub fn new(language: SyntaxLanguage) -> Highlighter {
        let mut parser = Parser::new();
        parser.set_language(&config(language).language).expect("versão de ABI da gramática");
        Highlighter { language, parser, tree: None, cursor: QueryCursor::new(), mode: HighlightMode::Complete, parsed_once: false, cancels_in_row: 0 }
    }

    pub fn mode(&self) -> HighlightMode {
        self.mode
    }

    /// Processa um pedido. Todo pedido tem de passar por aqui, em ordem (as edições
    /// dele precisam chegar à árvore); um pedido superado pode deixar de fazer o
    /// reparse (agrupamento) ou ser cancelado depois de `CANCEL_AFTER` de trabalho,
    /// no máximo `MAX_CANCELS` vezes seguidas. `None`: cancelado.
    pub fn process(&mut self, request: &SyntaxRequest) -> Option<SyntaxResult> {
        if request.reset {
            self.tree = None;
        } else if let Some(tree) = self.tree.as_mut() {
            for edit in &request.edits {
                tree.edit(edit);
            }
        }
        if request.language != self.language {
            self.language = request.language;
            self.parser.set_language(&config(self.language).language).expect("versão de ABI da gramática");
            self.tree = None;
        }
        // Agrupamento: um pedido já superado, sem começar, não faz o reparse.
        if request.is_superseded() && self.cancels_in_row < MAX_CANCELS {
            self.cancels_in_row += 1;
            return None;
        }
        let len = request.rope.byte_len();
        self.mode = match self.mode {
            HighlightMode::OffUnrecognized => HighlightMode::OffUnrecognized,
            HighlightMode::Complete if len as f64 > COMPLETE_LIMIT_BYTES as f64 * (1.0 + HYSTERESIS) => HighlightMode::OffTooLarge,
            HighlightMode::OffTooLarge if (len as f64) < COMPLETE_LIMIT_BYTES as f64 * (1.0 - HYSTERESIS) => HighlightMode::Complete,
            HighlightMode::Complete if !self.parsed_once && len > COMPLETE_LIMIT_BYTES => HighlightMode::OffTooLarge,
            other => other,
        };
        if self.mode != HighlightMode::Complete {
            self.tree = None; // devolve a memória
            self.cancels_in_row = 0;
            return Some(self.result(request, Vec::new(), false, Duration::ZERO, Duration::ZERO));
        }

        let start = Instant::now();
        let superseded = request.superseded.clone();
        let allow_cancel = self.cancels_in_row < MAX_CANCELS;
        let mut progress = |_: &ParseState| {
            if allow_cancel && superseded.load(Ordering::Relaxed) && start.elapsed() >= CANCEL_AFTER { ControlFlow::Break(()) } else { ControlFlow::Continue(()) }
        };
        let mut reader = Reader { rope: &request.rope, chunk_start: 0, chunk: "", rest: None };
        let options = ParseOptions::new().progress_callback(&mut progress);
        let old = self.tree.take();
        let parsed = self.parser.parse_with_options(&mut |offset, _| reader.read(offset), old.as_ref(), Some(options));
        let Some(tree) = parsed else {
            // Cancelado: a árvore antiga (já editada) continua sendo a base.
            self.parser.reset();
            self.tree = old;
            self.cancels_in_row += 1;
            return None;
        };
        self.cancels_in_row = 0;
        let parse_time = start.elapsed();
        if !self.parsed_once {
            self.parsed_once = true;
            if error_fraction(&tree) > UNRECOGNIZED_LIMIT {
                self.mode = HighlightMode::OffUnrecognized;
                return Some(self.result(request, Vec::new(), true, parse_time, Duration::ZERO));
            }
        }
        let has_error = tree.root_node().has_error();
        self.tree = Some(tree);
        let start = Instant::now();
        let spans = self.highlight(&request.rope, request.range.clone());
        let query_time = start.elapsed();
        Some(self.result(request, spans, has_error, parse_time, query_time))
    }

    fn result(&self, request: &SyntaxRequest, spans: Vec<StyleSpan>, has_error: bool, parse_time: Duration, query_time: Duration) -> SyntaxResult {
        SyntaxResult { revision: request.revision, seq: request.seq, range: request.range.clone(), spans, mode: self.mode, has_error, parse_time, query_time }
    }

    /// Trechos de estilo de `range`. A consulta é limitada ao trecho: o custo depende
    /// do tamanho do trecho, não do documento.
    fn highlight(&mut self, rope: &Rope, range: Range<usize>) -> Vec<StyleSpan> {
        let Some(tree) = self.tree.as_ref() else { return Vec::new() };
        let config = config(self.language);
        let mut captures: Vec<Capture> = Vec::new();
        self.cursor.set_byte_range(range.clone());
        let mut found = self.cursor.captures(&config.highlights, tree.root_node(), RopeText { rope });
        while let Some((m, index)) = found.next() {
            let capture = m.captures()[*index];
            let Some(style) = config.capture_styles[capture.index as usize] else { continue };
            let r = capture.node.byte_range();
            if r.end <= range.start || r.start >= range.end || r.is_empty() {
                continue;
            }
            captures.push(Capture { start: r.start, end: r.end, pattern: m.pattern_index as u32, style });
        }
        resolve_captures(captures, range)
    }

    /// Árvore atual em texto (testes: comparação do incremental com o parse do zero).
    pub fn tree_sexp(&self) -> Option<String> {
        self.tree.as_ref().map(|t| t.root_node().to_sexp())
    }

    /// Intervalos de bytes dos nós de erro ou ausentes (testes).
    pub fn error_ranges(&self) -> Vec<Range<usize>> {
        let mut out = Vec::new();
        let Some(tree) = self.tree.as_ref() else { return out };
        let mut stack = vec![tree.root_node()];
        let mut cursor = tree.walk();
        while let Some(node) = stack.pop() {
            if node.is_error() || node.is_missing() {
                out.push(node.byte_range());
                continue;
            }
            if node.has_error() {
                stack.extend(node.children(&mut cursor));
            }
        }
        out
    }
}

/// Fração dos bytes que a gramática não reconheceu: dentro de nós ERROR e fora de
/// qualquer nó nomeado filho (os itens reconhecidos dentro de um ERROR contam como
/// reconhecidos). Pilha explícita, sem recursão.
fn error_fraction(tree: &Tree) -> f64 {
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

struct Capture {
    start: usize,
    end: usize,
    pattern: u32,
    style: Style,
}

/// Capturas sobrepostas → trechos planos, com a precedência do `tree-sitter-highlight`:
/// nó interno vence o externo; no mesmo nó, o padrão posterior da consulta vence.
fn resolve_captures(mut captures: Vec<Capture>, range: Range<usize>) -> Vec<StyleSpan> {
    if captures.is_empty() {
        return Vec::new();
    }
    captures.sort_unstable_by(|a, b| a.start.cmp(&b.start).then(b.end.cmp(&a.end)).then(a.pattern.cmp(&b.pattern)));
    let base = range.start;
    let mut paint = vec![0u8; range.len()];
    for c in &captures {
        let s = c.start.max(range.start) - base;
        let e = c.end.min(range.end) - base;
        paint[s..e].fill(c.style as u8);
    }
    let mut spans = Vec::new();
    let mut i = 0;
    while i < paint.len() {
        let value = paint[i];
        let run = i;
        while i < paint.len() && paint[i] == value {
            i += 1;
        }
        if value != 0 {
            // SAFETY não é necessária: a pintura só recebe valores de `Style`.
            let style = STYLES[value as usize - 1];
            spans.push(StyleSpan { start: base + run, end: base + i, style });
        }
    }
    spans
}

const STYLES: [Style; 15] = [
    Style::Comment,
    Style::Keyword,
    Style::String,
    Style::Escape,
    Style::Number,
    Style::Constant,
    Style::Type,
    Style::Function,
    Style::Variable,
    Style::Parameter,
    Style::Property,
    Style::Operator,
    Style::Punctuation,
    Style::Attribute,
    Style::Label,
];

/// Entrega ao Tree-sitter os pedaços da rope sem copiar o documento. Leitura
/// sequencial em O(1); salto em O(log n).
struct Reader<'a> {
    rope: &'a Rope,
    chunk_start: usize,
    chunk: &'a str,
    rest: Option<Chunks<'a>>,
}

impl<'a> Reader<'a> {
    fn read(&mut self, offset: usize) -> &'a [u8] {
        if offset >= self.rope.byte_len() {
            return &[];
        }
        loop {
            let chunk_end = self.chunk_start + self.chunk.len();
            if offset >= self.chunk_start && offset < chunk_end {
                return &self.chunk.as_bytes()[offset - self.chunk_start..];
            }
            if offset >= chunk_end
                && let Some(rest) = self.rest.as_mut()
                && offset - chunk_end < 4096
            {
                match rest.next() {
                    Some(next) => {
                        self.chunk_start = chunk_end;
                        self.chunk = next;
                        continue;
                    }
                    None => return &[],
                }
            }
            // O Tree-sitter pode pedir um byte no meio de um caractere: recua até a
            // fronteira e devolve a partir do byte pedido.
            let mut boundary = offset;
            while !self.rope.is_char_boundary(boundary) {
                boundary -= 1;
            }
            let mut chunks = self.rope.byte_slice(boundary..).chunks();
            self.chunk = chunks.next().unwrap_or("");
            self.chunk_start = boundary;
            self.rest = Some(chunks);
        }
    }
}

/// Texto dos nós para os predicados da consulta (`#match?`, `#eq?`), em pedaços.
struct RopeText<'a> {
    rope: &'a Rope,
}

type ChunkBytes<'a> = std::iter::Map<Chunks<'a>, fn(&'a str) -> &'a [u8]>;

impl<'a> TextProvider<&'a [u8]> for RopeText<'a> {
    type I = ChunkBytes<'a>;
    fn text(&mut self, node: Node) -> Self::I {
        let len = self.rope.byte_len();
        let mut s = node.start_byte().min(len);
        while !self.rope.is_char_boundary(s) {
            s -= 1;
        }
        let mut e = node.end_byte().clamp(s, len);
        while !self.rope.is_char_boundary(e) {
            e += 1;
        }
        self.rope.byte_slice(s..e).chunks().map(str::as_bytes as fn(&'a str) -> &'a [u8])
    }
}

// ───────────── lado do documento (thread principal) ─────────────

/// Estado de destaque do documento, na thread principal.
pub(crate) struct SyntaxTracking {
    language: SyntaxLanguage,
    /// Edições ainda não enviadas num pedido.
    pending: Vec<InputEdit>,
    reset: bool,
    /// Edições feitas depois da revisão exibida (para deslocar um resultado antigo).
    since_shown: Vec<(u64, InputEdit)>,
    /// Estilos exibidos (deslocados até a revisão atual) e a revisão de onde vieram.
    spans: Vec<StyleSpan>,
    shown_revision: Option<u64>,
    /// Último pedido emitido e o do resultado exibido (ou o do último descarte).
    issued_seq: u64,
    shown_seq: u64,
    mode: HighlightMode,
    guards_in_row: u32,
    last_request: Option<Arc<AtomicBool>>,
}

fn point(rope: &Rope, byte: usize) -> Point {
    let row = rope.line_of_byte(byte);
    Point { row, column: byte - rope.byte_of_line(row) }
}

/// Desloca trechos calculados antes de uma edição (ADR 0004, §2.7): o texto antes da
/// edição não muda; o depois é deslocado; o apagado perde o estilo; o digitado
/// dentro de um trecho (ou colado ao fim dele, na mesma linha) herda o estilo.
pub(crate) fn shift_spans(spans: &mut Vec<StyleSpan>, edit: &InputEdit) {
    let (start, old_end, new_end) = (edit.start_byte, edit.old_end_byte, edit.new_end_byte);
    let continues_word = old_end == start && new_end > start && edit.new_end_position.row == edit.start_position.row;
    spans.retain_mut(|span| {
        let o = *span;
        span.start = if o.start < start {
            o.start
        } else if o.start >= old_end {
            o.start - old_end + new_end
        } else {
            new_end
        };
        span.end = if o.end <= start {
            if continues_word && o.end == start && o.start < start { new_end } else { o.end }
        } else if o.end >= old_end {
            o.end - old_end + new_end
        } else {
            start
        };
        span.start < span.end
    });
}

impl Document {
    /// Liga o destaque para `language` (o primeiro pedido faz o parse do zero).
    pub fn enable_syntax(&mut self, language: SyntaxLanguage) {
        self.syntax = Some(Box::new(SyntaxTracking {
            language,
            pending: Vec::new(),
            reset: true,
            since_shown: Vec::new(),
            spans: Vec::new(),
            shown_revision: None,
            issued_seq: 0,
            shown_seq: 0,
            mode: HighlightMode::Complete,
            guards_in_row: 0,
            last_request: None,
        }));
    }

    pub fn syntax_language(&self) -> Option<SyntaxLanguage> {
        self.syntax.as_ref().map(|s| s.language)
    }

    /// Modo de destaque atual (o do último resultado aceito).
    pub fn highlight_mode(&self) -> Option<HighlightMode> {
        self.syntax.as_ref().map(|s| s.mode)
    }

    /// Registra uma edição em `start..start+removed` → `inserted` bytes (chamada por
    /// `apply`, antes de trocar o texto, com os pontos antigos, e depois, com o novo).
    pub(crate) fn syntax_edit_begin(&self, start: usize, old_end: usize) -> Option<(Point, Point)> {
        self.syntax.as_ref().map(|_| (point(&self.rope, start), point(&self.rope, old_end)))
    }

    pub(crate) fn syntax_edit_end(&mut self, begin: Option<(Point, Point)>, start: usize, old_end: usize, new_end: usize) {
        let Some((start_position, old_end_position)) = begin else { return };
        let new_end_position = point(&self.rope, new_end);
        let revision = self.revision();
        let Some(s) = self.syntax.as_mut() else { return };
        let edit = InputEdit { start_byte: start, old_end_byte: old_end, new_end_byte: new_end, start_position, old_end_position, new_end_position };
        s.pending.push(edit);
        s.since_shown.push((revision, edit));
        shift_spans(&mut s.spans, &edit);
    }

    /// O texto mudou de um jeito que não vira edição incremental (troca da rope
    /// inteira, várias trocas diretas): o próximo pedido faz o parse do zero e os
    /// estilos exibidos saem até o resultado novo.
    pub(crate) fn syntax_reset(&mut self) {
        if let Some(s) = self.syntax.as_mut() {
            s.reset = true;
            s.pending.clear();
            s.since_shown.clear();
            s.spans.clear();
            // Resultados de pedidos já emitidos descrevem o texto de antes: descartados.
            s.shown_seq = s.issued_seq;
        }
    }

    /// Pedido de destaque das linhas `first_line..first_line+line_count` (com folga
    /// escolhida pelo chamador). Barato: cópia O(1) da rope e as edições pendentes.
    /// Marca o pedido anterior como superado.
    pub fn syntax_request(&mut self, first_line: u64, line_count: u64) -> Option<SyntaxRequest> {
        let total = self.display_line_count();
        let len = self.rope.byte_len();
        let start = if (first_line as usize) < self.rope.line_len() { self.rope.byte_of_line(first_line as usize) } else { len };
        let end_line = first_line.saturating_add(line_count).min(total);
        let end = if (end_line as usize) < self.rope.line_len() { self.rope.byte_of_line(end_line as usize) } else { len };
        let revision = self.revision();
        let rope = self.rope.clone();
        let s = self.syntax.as_mut()?;
        if let Some(previous) = s.last_request.take() {
            previous.store(true, Ordering::Relaxed);
        }
        let superseded = Arc::new(AtomicBool::new(false));
        s.last_request = Some(superseded.clone());
        s.issued_seq += 1;
        let request = SyntaxRequest { rope, revision, seq: s.issued_seq, edits: std::mem::take(&mut s.pending), reset: std::mem::take(&mut s.reset), range: start.min(end)..end, language: s.language, superseded };
        Some(request)
    }

    /// Aceita um resultado: só se vier de um pedido mais novo que o exibido; deslocado pelas edições
    /// feitas depois dele; com a proteção contra atualização destrutiva. Devolve se
    /// os estilos exibidos mudaram.
    pub fn accept_syntax(&mut self, result: SyntaxResult) -> bool {
        let Some(s) = self.syntax.as_mut() else { return false };
        if result.seq <= s.shown_seq {
            return false;
        }
        let mut spans = result.spans;
        for (revision, edit) in &s.since_shown {
            if *revision > result.revision {
                shift_spans(&mut spans, edit);
            }
        }
        s.since_shown.retain(|(revision, _)| *revision > result.revision);
        s.mode = result.mode;
        // Proteção contra atualização destrutiva (ADR 0004, §2.6), no trecho do resultado.
        let styled = |v: &[StyleSpan], r: &Range<usize>| -> u64 { v.iter().map(|x| x.end.min(r.end).saturating_sub(x.start.max(r.start)) as u64).sum() };
        let window = shifted_range(&result.range, &s.since_shown);
        let before = styled(&s.spans, &window);
        let after = styled(&spans, &window);
        if result.has_error && before >= GUARD_MIN_BYTES && after * 2 < before && s.guards_in_row < GUARD_MAX {
            s.guards_in_row += 1;
            s.shown_seq = result.seq;
            s.shown_revision = Some(result.revision);
            return false; // mantém os estilos anteriores (já deslocados)
        }
        s.guards_in_row = 0;
        s.spans = spans;
        s.shown_seq = result.seq;
        s.shown_revision = Some(result.revision);
        true
    }

    /// Revisão dos estilos exibidos.
    pub fn syntax_shown_revision(&self) -> Option<u64> {
        self.syntax.as_ref().and_then(|s| s.shown_revision)
    }

    /// Estilos exibidos, em bytes (testes e diagnóstico).
    pub fn syntax_spans(&self) -> Vec<StyleSpan> {
        self.syntax.as_ref().map(|s| s.spans.clone()).unwrap_or_default()
    }

    /// Estilos das linhas `first_line..first_line+count` em UTF-16, por linha: quádruplas
    /// `[linha, início16, comprimento16, estilo]`, com a coluna relativa ao início da
    /// linha. Só os primeiros `max_bytes` de cada linha são convertidos (linhas longas
    /// são tratadas por segmento em `syntax_runs`).
    pub fn syntax_lines(&self, first_line: u64, count: u64, max_bytes: u64) -> Vec<u32> {
        let mut out = Vec::new();
        let Some(s) = self.syntax.as_ref() else { return out };
        if s.spans.is_empty() {
            return out;
        }
        let total = self.display_line_count();
        for line in first_line..first_line.saturating_add(count).min(total) {
            let start = self.line_start(line) as usize;
            let end = self.line_content_end(line) as usize;
            self.utf16_runs(&s.spans, line as u32, start, start, end.min(start + max_bytes as usize), &mut out);
        }
        out
    }

    /// Estilos de um trecho `from..to` (bytes da linha `line`, a partir do início
    /// dela), em UTF-16 relativo a `from`: quádruplas `[linha, início16, comprimento16,
    /// estilo]`. Para os segmentos de linhas longas (R1).
    pub fn syntax_runs(&self, line: u64, from: u64, to: u64) -> Vec<u32> {
        let mut out = Vec::new();
        let Some(s) = self.syntax.as_ref() else { return out };
        let start = self.line_start(line) as usize;
        let end = self.line_content_end(line) as usize;
        let a = (start + from as usize).min(end);
        let b = (start + to as usize).clamp(a, end);
        self.utf16_runs(&s.spans, line as u32, a, a, b, &mut out);
        out
    }

    /// Converte os trechos que caem em `from..to` (bytes absolutos) para UTF-16 a
    /// partir de `origin`. Percorre só o texto até o fim do último trecho.
    fn utf16_runs(&self, spans: &[StyleSpan], line: u32, origin: usize, from: usize, to: usize, out: &mut Vec<u32>) {
        let first = spans.partition_point(|x| x.end <= from);
        let mut iter = spans[first..].iter().take_while(|x| x.start < to).peekable();
        if iter.peek().is_none() {
            return;
        }
        let mut chars = self.rope.byte_slice(origin..to).chars();
        let (mut byte, mut unit) = (origin, 0u32);
        let mut advance = |target: usize, byte: &mut usize, unit: &mut u32| {
            while *byte < target {
                let Some(c) = chars.next() else { break };
                *byte += c.len_utf8();
                *unit += c.len_utf16() as u32;
            }
        };
        for span in iter {
            advance(span.start.max(from), &mut byte, &mut unit);
            let s16 = unit;
            advance(span.end.min(to), &mut byte, &mut unit);
            if unit > s16 {
                out.extend([line, s16, unit - s16, span.style as u32]);
            }
        }
    }
}

/// Trecho de um resultado deslocado pelas edições posteriores (para comparar com os
/// estilos exibidos, que já estão na revisão atual).
fn shifted_range(range: &Range<usize>, edits: &[(u64, InputEdit)]) -> Range<usize> {
    let mut r = range.clone();
    for (_, e) in edits {
        let map = |p: usize| if p >= e.old_end_byte { p - e.old_end_byte + e.new_end_byte } else if p > e.start_byte { e.new_end_byte } else { p };
        r = map(r.start)..map(r.end).max(map(r.start));
    }
    r
}
