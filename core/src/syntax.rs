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
//! Modos (ADR 0004, §2.5 e §2.6; parâmetros da §4, em `HighlightBudget`):
//! - completo até o orçamento de memória do código (192 MiB ÷ 47 ≈ 4,1 MiB);
//! - janela (viewport ± 32 KiB, início alinhado à linha) até 128 MiB;
//! - desligado acima disso;
//! - histerese de 10%: sai do modo ao passar do limite, só volta abaixo de 90% dele;
//! - latência: 5 reparses incrementais seguidos de 100 ms ou mais levam à janela; o
//!   modo completo é tentado de novo depois de 2 s sem pedidos, com o intervalo
//!   dobrando até 60 s, e o intervalo volta a 2 s depois de 60 s seguidos no modo
//!   completo (decisão do fundador, 2026-11-24);
//! - desligado também se o primeiro parse não reconhece mais da metade dos bytes.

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

/// Linguagem do Tree-sitter (para outras consultas sobre a mesma árvore, bloco 7).
pub(crate) fn language_of(language: SyntaxLanguage) -> Language {
    config(language).language.clone()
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
    /// Arquivo acima do orçamento do modo completo: só uma janela em volta do viewport.
    WindowTooLarge,
    /// Reparses lentos seguidos no modo completo: janela até a nova tentativa.
    WindowSlow,
    /// Arquivo acima do limite do modo janela.
    OffTooLarge,
    /// O primeiro parse não reconheceu mais da metade dos bytes: desligado até reabrir.
    OffUnrecognized,
}

impl HighlightMode {
    pub fn is_window(self) -> bool {
        matches!(self, HighlightMode::WindowTooLarge | HighlightMode::WindowSlow)
    }
}

/// Orçamento de memória por documento, no modo completo (ADR 0004, §4).
const PER_DOCUMENT_PEAK: usize = 192 << 20;
/// Fator de pico de memória do Tree-sitter em código (T4 da PoC-4).
const CODE_PEAK_FACTOR: usize = 47;
/// Limite do modo completo em código: 192 MiB ÷ 47 ≈ 4,1 MiB.
pub const COMPLETE_LIMIT_BYTES: usize = PER_DOCUMENT_PEAK / CODE_PEAK_FACTOR;
/// Limite do modo janela: acima dele, desligado.
pub const WINDOW_LIMIT_BYTES: usize = 128 << 20;

/// Parâmetros operacionais do destaque (ADR 0004, §4). Os valores padrão são os do
/// ADR; os testes injetam outros para exercitar as transições sem arquivos enormes
/// nem dependência do relógio.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct HighlightBudget {
    /// Maior documento no modo completo.
    pub complete_limit: usize,
    /// Maior documento no modo janela.
    pub window_limit: usize,
    /// Margem da janela em volta do viewport (bytes, cada lado).
    pub window_margin: usize,
    /// Maior viewport considerado para a janela (proteção contra um "viewport" que
    /// seja uma linha gigante inteira: a janela nunca vira o documento).
    pub window_viewport_max: usize,
    /// Histerese da troca de modo: sair ao passar do limite, voltar abaixo de
    /// `limite × (1 − histerese)`.
    pub hysteresis: f64,
    /// Fração de bytes não reconhecidos no primeiro parse que desliga o destaque.
    pub unrecognized_limit: f64,
    /// Reparse incremental lento, e quantos seguidos levam ao modo janela.
    pub slow_reparse: Duration,
    pub slow_reparse_count: u32,
    /// Nova tentativa do modo completo depois deste tempo sem pedidos, dobrando a cada
    /// tentativa até `retry_idle_max`; volta a `retry_idle` depois de
    /// `retry_reset_after` seguidos no modo completo (decisão do fundador, 2026-11-24).
    pub retry_idle: Duration,
    pub retry_idle_max: Duration,
    pub retry_reset_after: Duration,
    /// Cancelamento: só depois deste tempo de trabalho, no máximo `max_cancels` seguidos.
    pub cancel_after: Duration,
    pub max_cancels: u32,
    /// Atualização destrutiva: perda de mais da metade dos bytes com estilo no viewport
    /// (mínimo `guard_min_bytes`), num resultado de árvore com erro; desiste depois de
    /// `guard_max` proteções seguidas.
    pub guard_min_bytes: u64,
    pub guard_max: u32,
}

impl Default for HighlightBudget {
    fn default() -> Self {
        HighlightBudget {
            complete_limit: COMPLETE_LIMIT_BYTES,
            window_limit: WINDOW_LIMIT_BYTES,
            window_margin: 32 << 10,
            window_viewport_max: 1 << 20,
            hysteresis: 0.10,
            unrecognized_limit: 0.5,
            slow_reparse: Duration::from_millis(100),
            slow_reparse_count: 5,
            retry_idle: Duration::from_secs(2),
            retry_idle_max: Duration::from_secs(60),
            retry_reset_after: Duration::from_secs(60),
            cancel_after: Duration::from_millis(8),
            max_cancels: 2,
            guard_min_bytes: 64,
            guard_max: 3,
        }
    }
}

impl HighlightBudget {
    fn shrink(&self, limit: usize) -> usize {
        (limit as f64 * (1.0 - self.hysteresis)) as usize
    }

    /// Modo pelo tamanho, partindo do atual (histerese: sai ao passar do limite e só
    /// volta para o modo melhor abaixo de 90% dele). Não trata latência nem
    /// reconhecimento.
    pub fn mode_for_size(&self, len: usize, current: Option<HighlightMode>) -> HighlightMode {
        let degraded_by_size = matches!(current, Some(HighlightMode::WindowTooLarge | HighlightMode::OffTooLarge));
        let complete_ok = if degraded_by_size { len <= self.shrink(self.complete_limit) } else { len <= self.complete_limit };
        if complete_ok {
            return HighlightMode::Complete;
        }
        let window_ok = if current == Some(HighlightMode::OffTooLarge) { len <= self.shrink(self.window_limit) } else { len <= self.window_limit };
        if window_ok { HighlightMode::WindowTooLarge } else { HighlightMode::OffTooLarge }
    }

    /// Janela do modo janela: viewport (limitado a `window_viewport_max`) com
    /// `window_margin` de cada lado; o início é alinhado ao começo da linha quando isso
    /// não aumenta a janela em mais de uma margem (numa linha gigante, corta em bytes).
    pub fn window_for(&self, rope: &Rope, viewport: &Range<usize>) -> Range<usize> {
        let len = rope.byte_len();
        let vs = viewport.start.min(len);
        let ve = viewport.end.clamp(vs, len).min(vs.saturating_add(self.window_viewport_max));
        // Margem em bytes: os cortes recuam (início) ou avançam (fim) até um limite de
        // caractere antes de qualquer consulta à rope.
        let mut start = vs.saturating_sub(self.window_margin);
        while !rope.is_char_boundary(start) {
            start -= 1;
        }
        let aligned = rope.byte_of_line(rope.line_of_byte(start));
        let start = if start - aligned <= self.window_margin { aligned } else { start };
        let mut end = ve.saturating_add(self.window_margin).min(len);
        while !rope.is_char_boundary(end) {
            end += 1;
        }
        start..end
    }
}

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
    /// Trecho visível (bytes): centro da janela e medida da proteção destrutiva.
    viewport: Range<usize>,
    /// Trecho a destacar (bytes): o viewport com folga.
    range: Range<usize>,
    language: SyntaxLanguage,
    /// Um pedido mais novo já existe.
    superseded: Arc<AtomicBool>,
    /// Pede também os símbolos do documento (bloco 7). Um pedido assim nunca é
    /// agrupado nem cancelado: o usuário está esperando a lista.
    symbols: bool,
}

impl SyntaxRequest {
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn is_superseded(&self) -> bool {
        self.superseded.load(Ordering::Relaxed)
    }
    /// Número do pedido (testes).
    #[doc(hidden)]
    pub fn seq_for_tests(&self) -> u64 {
        self.seq
    }
}

/// Resultado de um pedido, para a thread principal.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyntaxResult {
    pub revision: u64,
    pub seq: u64,
    pub viewport: Range<usize>,
    pub range: Range<usize>,
    pub spans: Vec<StyleSpan>,
    pub mode: HighlightMode,
    /// Trecho parseado no modo janela.
    pub window: Option<Range<usize>>,
    /// O viewport passou de `window_viewport_max` e a janela não cobre todo ele: o
    /// destaque desta parte é parcial (a renderização avisa; os estilos já exibidos
    /// fora do trecho coberto ficam, deslocados).
    pub viewport_clipped: bool,
    /// A árvore tem nós de erro (para a proteção contra atualização destrutiva).
    pub has_error: bool,
    /// No modo janela por latência: tempo sem pedidos depois do qual um pedido faz a
    /// nova tentativa do modo completo (o app agenda um pedido para esse momento).
    pub retry_after: Option<Duration>,
    /// Tempo do parse e da consulta (instrumentação).
    pub parse_time: Duration,
    pub query_time: Duration,
    /// Símbolos do documento, quando pedidos (bloco 7): `Some` só no modo completo,
    /// com a árvore do arquivo inteiro; `None` nos outros modos (a lista seria
    /// parcial, e nunca é apresentada como completa) ou quando não foram pedidos.
    pub symbols: Option<Vec<crate::symbols::Symbol>>,
    /// Os símbolos foram pedidos neste pedido.
    pub symbols_requested: bool,
    /// Tempo da extração dos símbolos (instrumentação).
    pub symbols_time: Duration,
}

/// Parser e árvore de um documento. Vive na fila de segundo plano.
pub struct Highlighter {
    language: SyntaxLanguage,
    budget: HighlightBudget,
    parser: Parser,
    /// Árvore incremental do modo completo (a do modo janela não é guardada).
    tree: Option<Tree>,
    cursor: QueryCursor,
    mode: HighlightMode,
    parsed_once: bool,
    cancels_in_row: u32,
    /// O parser está limitado a uma janela (`set_included_ranges`).
    windowed: bool,
    /// Proteção por latência.
    slow_streak: u32,
    slow_degraded: bool,
    retry_idle: Duration,
    last_request: Option<Instant>,
    complete_since: Option<Instant>,
    /// Instrumentação: degradações por latência e novas tentativas.
    pub slow_degradations: u32,
    pub retries: u32,
}

impl Highlighter {
    pub fn new(language: SyntaxLanguage) -> Highlighter {
        Highlighter::with_budget(language, HighlightBudget::default())
    }

    pub fn with_budget(language: SyntaxLanguage, budget: HighlightBudget) -> Highlighter {
        let mut parser = Parser::new();
        parser.set_language(&config(language).language).expect("versão de ABI da gramática");
        Highlighter {
            language,
            budget,
            parser,
            tree: None,
            cursor: QueryCursor::new(),
            mode: HighlightMode::Complete,
            parsed_once: false,
            cancels_in_row: 0,
            windowed: false,
            slow_streak: 0,
            slow_degraded: false,
            retry_idle: budget.retry_idle,
            last_request: None,
            complete_since: None,
            slow_degradations: 0,
            retries: 0,
        }
    }

    pub fn mode(&self) -> HighlightMode {
        self.mode
    }

    /// Intervalo atual da nova tentativa do modo completo.
    pub fn retry_idle(&self) -> Duration {
        self.retry_idle
    }

    pub fn process(&mut self, request: &SyntaxRequest) -> Option<SyntaxResult> {
        self.process_at(request, Instant::now())
    }

    /// Processa um pedido no instante `now` (relógio injetável nos testes). Todo pedido
    /// tem de passar por aqui, em ordem (as edições dele precisam chegar à árvore); um
    /// pedido superado pode deixar de fazer o reparse (agrupamento) ou ser cancelado
    /// depois de `cancel_after` de trabalho, no máximo `max_cancels` vezes seguidas.
    /// `None`: cancelado.
    pub fn process_at(&mut self, request: &SyntaxRequest, now: Instant) -> Option<SyntaxResult> {
        let b = self.budget;
        let idle = self.last_request.map_or(Duration::ZERO, |t| now.saturating_duration_since(t));
        self.last_request = Some(now);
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
        if request.is_superseded() && !request.symbols && self.cancels_in_row < b.max_cancels {
            self.cancels_in_row += 1;
            return None;
        }

        // Modo: tamanho (com histerese), depois latência; não reconhecido é definitivo.
        let previous = self.mode;
        if previous != HighlightMode::OffUnrecognized {
            let current = if self.parsed_once { Some(previous) } else { None };
            let mut mode = b.mode_for_size(request.rope.byte_len(), current);
            if mode == HighlightMode::Complete && self.slow_degraded {
                if idle >= self.retry_idle {
                    // Nova tentativa do modo completo; a próxima espera o dobro.
                    self.slow_degraded = false;
                    self.retries += 1;
                    self.retry_idle = (self.retry_idle * 2).min(b.retry_idle_max);
                } else {
                    mode = HighlightMode::WindowSlow;
                }
            }
            self.mode = mode;
        }
        if self.mode == HighlightMode::Complete {
            let since = *self.complete_since.get_or_insert(now);
            if previous != HighlightMode::Complete {
                self.complete_since = Some(now);
            } else if now.saturating_duration_since(since) >= b.retry_reset_after {
                self.retry_idle = b.retry_idle; // 60 s seguidos no modo completo
            }
        } else {
            self.complete_since = None;
            self.slow_streak = 0;
            self.tree = None; // sair do modo completo devolve a memória
        }
        match self.mode {
            HighlightMode::OffTooLarge | HighlightMode::OffUnrecognized => {
                self.cancels_in_row = 0;
                Some(self.result(request, Vec::new(), None, false, Duration::ZERO, Duration::ZERO))
            }
            HighlightMode::Complete => self.process_complete(request),
            HighlightMode::WindowTooLarge | HighlightMode::WindowSlow => self.process_window(request),
        }
    }

    fn parse(&mut self, request: &SyntaxRequest, old: Option<&Tree>) -> Option<Tree> {
        let start = Instant::now();
        let superseded = request.superseded.clone();
        let allow_cancel = !request.symbols && self.cancels_in_row < self.budget.max_cancels;
        let cancel_after = self.budget.cancel_after;
        let mut progress = |_: &ParseState| {
            if allow_cancel && superseded.load(Ordering::Relaxed) && start.elapsed() >= cancel_after { ControlFlow::Break(()) } else { ControlFlow::Continue(()) }
        };
        let mut reader = Reader { rope: &request.rope, chunk_start: 0, chunk: "", rest: None };
        let options = ParseOptions::new().progress_callback(&mut progress);
        let parsed = self.parser.parse_with_options(&mut |offset, _| reader.read(offset), old, Some(options));
        if parsed.is_none() {
            self.parser.reset();
            self.cancels_in_row += 1;
        } else {
            self.cancels_in_row = 0;
        }
        parsed
    }

    /// Primeiro parse: texto não reconhecido desliga o destaque até reabrir.
    fn unrecognized(&mut self, tree: &Tree) -> bool {
        if self.parsed_once {
            return false;
        }
        self.parsed_once = true;
        if error_fraction(tree) > self.budget.unrecognized_limit {
            self.mode = HighlightMode::OffUnrecognized;
            self.tree = None;
            return true;
        }
        false
    }

    fn process_complete(&mut self, request: &SyntaxRequest) -> Option<SyntaxResult> {
        if self.windowed {
            self.parser.set_included_ranges(&[]).expect("documento inteiro");
            self.windowed = false;
        }
        let start = Instant::now();
        let old = self.tree.take();
        let incremental = old.is_some();
        let Some(tree) = self.parse(request, old.as_ref()) else {
            // Cancelado: a árvore antiga (já editada) continua sendo a base.
            self.tree = old;
            return None;
        };
        drop(old);
        let parse_time = start.elapsed();
        if self.unrecognized(&tree) {
            return Some(self.result(request, Vec::new(), None, true, parse_time, Duration::ZERO));
        }
        // Proteção por latência: só reparses incrementais contam.
        if incremental && parse_time >= self.budget.slow_reparse {
            self.slow_streak += 1;
        } else {
            self.slow_streak = 0;
        }
        let has_error = tree.root_node().has_error();
        self.tree = Some(tree);
        let start = Instant::now();
        let spans = self.highlight(&request.rope, request.range.clone());
        let query_time = start.elapsed();
        // Símbolos com a árvore do arquivo inteiro (antes de uma possível troca de modo).
        let start = Instant::now();
        let symbols = if request.symbols { self.tree.as_ref().map(|t| crate::symbols::document_symbols(t, &request.rope, self.language)) } else { None };
        let symbols_time = start.elapsed();
        if self.slow_streak >= self.budget.slow_reparse_count {
            // Este resultado ainda vale; os próximos pedidos usam a janela.
            self.slow_streak = 0;
            self.slow_degraded = true;
            self.slow_degradations += 1;
            self.mode = HighlightMode::WindowSlow;
            self.tree = None;
            self.complete_since = None;
        }
        let mut result = self.result(request, spans, None, has_error, parse_time, query_time);
        result.symbols = symbols;
        result.symbols_time = symbols_time;
        Some(result)
    }

    /// Modo janela: parse do zero só da janela em volta do viewport, sem copiar o texto
    /// (`set_included_ranges`); a árvore da janela não é guardada.
    fn process_window(&mut self, request: &SyntaxRequest) -> Option<SyntaxResult> {
        let rope = &request.rope;
        let window = self.budget.window_for(rope, &request.viewport);
        let range = tree_sitter::Range { start_byte: window.start, end_byte: window.end, start_point: point(rope, window.start), end_point: point(rope, window.end) };
        self.parser.set_included_ranges(&[range]).expect("janela válida");
        self.windowed = true;
        let start = Instant::now();
        let tree = self.parse(request, None)?;
        let parse_time = start.elapsed();
        if self.unrecognized(&tree) {
            return Some(self.result(request, Vec::new(), Some(window), true, parse_time, Duration::ZERO));
        }
        let has_error = tree.root_node().has_error();
        self.tree = Some(tree);
        let start = Instant::now();
        let r = request.range.start.max(window.start)..request.range.end.min(window.end);
        let spans = if r.start < r.end { self.highlight(rope, r) } else { Vec::new() };
        let query_time = start.elapsed();
        self.tree = None;
        Some(self.result(request, spans, Some(window), has_error, parse_time, query_time))
    }

    fn result(&self, request: &SyntaxRequest, spans: Vec<StyleSpan>, window: Option<Range<usize>>, has_error: bool, parse_time: Duration, query_time: Duration) -> SyntaxResult {
        SyntaxResult {
            revision: request.revision,
            seq: request.seq,
            viewport: request.viewport.clone(),
            range: request.range.clone(),
            spans,
            mode: self.mode,
            viewport_clipped: window.is_some() && request.viewport.len() > self.budget.window_viewport_max,
            window,
            has_error,
            retry_after: (self.mode == HighlightMode::WindowSlow).then_some(self.retry_idle),
            parse_time,
            query_time,
            symbols: None,
            symbols_requested: request.symbols,
            symbols_time: Duration::ZERO,
        }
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

    /// Símbolos pela consulta oficial, sobre a árvore atual e o texto do pedido já
    /// processado (testes: referência da extração por percurso, bloco 7).
    #[doc(hidden)]
    pub fn reference_symbols(&self, request: &SyntaxRequest) -> Option<Vec<crate::symbols::Symbol>> {
        self.tree.as_ref().map(|t| crate::symbols::document_symbols_by_query(t, &request.rope, self.language))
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
pub(crate) struct RopeText<'a> {
    rope: &'a Rope,
}

impl<'a> RopeText<'a> {
    pub(crate) fn new(rope: &'a Rope) -> RopeText<'a> {
        RopeText { rope }
    }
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
    /// O último resultado aceito cobriu só parte do viewport.
    partial: bool,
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
    /// Liga o destaque para `language` (o primeiro pedido faz o parse do zero). Religar
    /// descarta os resultados de pedidos anteriores: a numeração continua, e eles ficam
    /// mais velhos que o exibido.
    pub fn enable_syntax(&mut self, language: SyntaxLanguage) {
        let issued = self.disable_syntax();
        self.syntax = Some(Box::new(SyntaxTracking {
            language,
            pending: Vec::new(),
            reset: true,
            since_shown: Vec::new(),
            spans: Vec::new(),
            shown_revision: None,
            issued_seq: issued,
            shown_seq: issued,
            mode: HighlightMode::Complete,
            partial: false,
            guards_in_row: 0,
            last_request: None,
        }));
    }

    /// Desliga o destaque (por exemplo, "Salvar como…" com outra extensão). Devolve o
    /// número do último pedido emitido.
    pub fn disable_syntax(&mut self) -> u64 {
        let Some(s) = self.syntax.take() else { return self.syntax_seq_base };
        if let Some(previous) = s.last_request {
            previous.store(true, Ordering::Relaxed);
        }
        self.syntax_seq_base = s.issued_seq;
        s.issued_seq
    }

    pub fn syntax_language(&self) -> Option<SyntaxLanguage> {
        self.syntax.as_ref().map(|s| s.language)
    }

    /// Modo de destaque atual (o do último resultado aceito).
    pub fn highlight_mode(&self) -> Option<HighlightMode> {
        self.syntax.as_ref().map(|s| s.mode)
    }

    /// O último resultado aceito cobriu só parte do viewport (viewport acima de
    /// `window_viewport_max` no modo janela).
    pub fn highlight_partial(&self) -> bool {
        self.syntax.as_ref().is_some_and(|s| s.partial)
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

    /// Início em bytes da linha `line` (o fim do texto depois da última).
    fn byte_of_display_line(&self, line: u64) -> usize {
        if (line as usize) < self.rope.line_len() { self.rope.byte_of_line(line as usize) } else { self.rope.byte_len() }
    }

    /// Pedido de destaque das linhas visíveis `first_line..first_line+line_count`, com
    /// `margin_lines` de folga de cada lado no trecho destacado. Barato: cópia O(1) da
    /// rope e as edições pendentes. Marca o pedido anterior como superado.
    pub fn syntax_request(&mut self, first_line: u64, line_count: u64, margin_lines: u64) -> Option<SyntaxRequest> {
        let total = self.display_line_count();
        let end_line = first_line.saturating_add(line_count).min(total);
        let viewport = self.byte_of_display_line(first_line)..self.byte_of_display_line(end_line);
        let range = self.byte_of_display_line(first_line.saturating_sub(margin_lines))..self.byte_of_display_line(end_line.saturating_add(margin_lines).min(total));
        self.syntax_request_bytes(viewport, range)
    }

    /// Pedido com o viewport e o trecho a destacar em bytes (segmentos de linhas
    /// longas, R1). Os limites são ajustados ao texto e a limites de caractere.
    pub fn syntax_request_bytes(&mut self, viewport: Range<usize>, range: Range<usize>) -> Option<SyntaxRequest> {
        self.make_syntax_request(viewport, range, false)
    }

    /// Pedido de destaque que também pede os símbolos do documento (bloco 7). Mesmo
    /// viewport e trecho de um pedido comum: o resultado também atualiza as cores.
    pub fn symbols_request(&mut self, viewport: Range<usize>, range: Range<usize>) -> Option<SyntaxRequest> {
        self.make_syntax_request(viewport, range, true)
    }

    fn make_syntax_request(&mut self, viewport: Range<usize>, range: Range<usize>, symbols: bool) -> Option<SyntaxRequest> {
        self.syntax.as_ref()?;
        let fit = |r: Range<usize>| -> Range<usize> {
            let len = self.rope.byte_len();
            let mut a = r.start.min(len);
            while !self.rope.is_char_boundary(a) {
                a -= 1;
            }
            let mut b = r.end.clamp(a, len);
            while !self.rope.is_char_boundary(b) {
                b += 1;
            }
            a..b
        };
        let (viewport, range) = (fit(viewport), fit(range));
        let revision = self.revision();
        let rope = self.rope.clone();
        let s = self.syntax.as_mut()?;
        if let Some(previous) = s.last_request.take() {
            previous.store(true, Ordering::Relaxed);
        }
        let superseded = Arc::new(AtomicBool::new(false));
        s.last_request = Some(superseded.clone());
        s.issued_seq += 1;
        let request = SyntaxRequest { rope, revision, seq: s.issued_seq, edits: std::mem::take(&mut s.pending), reset: std::mem::take(&mut s.reset), viewport, range, language: s.language, superseded, symbols };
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
        // Proteção contra atualização destrutiva (ADR 0004, §2.6 e §4), medida no
        // viewport do pedido, deslocado até a revisão atual.
        let budget = HighlightBudget::default();
        let styled = |v: &[StyleSpan], r: &Range<usize>| -> u64 { v.iter().map(|x| x.end.min(r.end).saturating_sub(x.start.max(r.start)) as u64).sum() };
        let viewport = shifted_range(&result.viewport, &s.since_shown);
        let before = styled(&s.spans, &viewport);
        let after = styled(&spans, &viewport);
        if result.has_error && before >= budget.guard_min_bytes && after * 2 < before && s.guards_in_row < budget.guard_max {
            s.guards_in_row += 1;
            s.shown_seq = result.seq;
            s.shown_revision = Some(result.revision);
            return false; // mantém os estilos anteriores (já deslocados)
        }
        s.guards_in_row = 0;
        s.partial = result.viewport_clipped;
        // O resultado vale para o trecho que ele cobre (o pedido, limitado à janela). Os
        // estilos já exibidos no resto do trecho pedido ficam (deslocados): nada some
        // por não ter sido coberto. Fora do trecho pedido, são descartados.
        let range = shifted_range(&result.range, &s.since_shown);
        let covered = match &result.window {
            Some(w) => {
                let w = shifted_range(w, &s.since_shown);
                range.start.max(w.start)..range.end.min(w.end).max(range.start.max(w.start))
            }
            None => range.clone(),
        };
        if covered != range {
            let mut kept: Vec<StyleSpan> = Vec::new();
            for x in &s.spans {
                for (a, b) in [(x.start.max(range.start), x.end.min(covered.start)), (x.start.max(covered.end), x.end.min(range.end))] {
                    if a < b {
                        kept.push(StyleSpan { start: a, end: b, style: x.style });
                    }
                }
            }
            kept.extend(spans);
            kept.sort_by_key(|x| x.start);
            spans = kept;
        }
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
    /// Limites no meio de um caractere (segmento cortado em bytes, `max_bytes`) recuam
    /// até o começo dele.
    fn utf16_runs(&self, spans: &[StyleSpan], line: u32, origin: usize, from: usize, to: usize, out: &mut Vec<u32>) {
        let floor = |mut i: usize| {
            while !self.rope.is_char_boundary(i) {
                i -= 1;
            }
            i
        };
        let (origin, from, to) = (floor(origin), floor(from), floor(to));
        if from >= to {
            return;
        }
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
