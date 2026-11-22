//! Parsing em segundo plano e o estado de estilos da thread principal.
//!
//! Comunicação sem lock no caminho da tecla:
//! - thread principal → worker: canal `std::sync::mpsc` (envio não bloqueia) e
//!   um `AtomicU64` com a revisão mais recente, lido pelo worker para cancelar
//!   um reparse superado;
//! - worker → thread principal: outro canal; a thread principal só faz
//!   `try_recv` (nunca espera).
//!
//! Nenhum `Mutex` é compartilhado entre as threads.

use std::collections::VecDeque;
use std::ops::Range;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use tree_sitter::InputEdit;

use crate::language::LanguageId;
use crate::policy::{DegradeReason, HighlightBudget, HighlightMode};
use crate::styles::{StyleSpan, clip_spans, shift_spans, utf16_line_runs};
use crate::syntax::{ParseOutcome, SyntaxState};
use crate::text::{Document, Revision, Snapshot};

pub enum Request {
    /// Uma edição, com o snapshot **depois** dela e o viewport atual (em
    /// coordenadas desse snapshot).
    Edit { snapshot: Snapshot, edit: InputEdit, viewport: Range<usize> },
    /// Só mudou o viewport (rolagem) ou é a abertura do documento.
    Viewport { snapshot: Snapshot, viewport: Range<usize> },
}

#[derive(Clone, Copy, Debug, Default)]
pub struct WorkerTiming {
    /// Requisições coalescidas neste resultado (edições acumuladas enquanto o
    /// worker estava ocupado).
    pub requests: usize,
    pub tree_edit: Duration,
    pub parse_host: Duration,
    pub parse_injections: Duration,
    pub highlight: Duration,
    /// Momento em que o resultado ficou pronto (para medir latência no harness).
    pub finished_at: Option<Instant>,
}

/// Em que condições o resultado foi calculado.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ResultInfo {
    pub mode: HighlightMode,
    /// Motivo de o modo não ser o completo (`None` no modo completo).
    pub reason: DegradeReason,
    /// A árvore usada contém ERROR ou MISSING (insumo da proteção contra
    /// resultados destrutivos na thread principal).
    pub has_error: bool,
}

/// Estilos do viewport calculados para uma revisão.
#[derive(Clone, Debug)]
pub struct HighlightResult {
    pub revision: Revision,
    pub viewport: Range<usize>,
    pub spans: Vec<StyleSpan>,
    pub timing: WorkerTiming,
    pub info: ResultInfo,
}

/// Quando abandonar um reparse superado por uma edição mais nova.
///
/// Cancelar sempre provoca **inanição** quando as edições chegam mais rápido que
/// um reparse (repetição de tecla, colagem em série, documento grande): nenhum
/// resultado fica pronto e a tela mostra só estilos deslocados. A política
/// padrão deixa os reparses curtos terminarem e limita cancelamentos seguidos.
#[derive(Clone, Copy, Debug)]
pub struct CancelPolicy {
    /// Só cancela depois de o reparse rodar por pelo menos este tempo.
    pub min_run: Duration,
    /// Depois de tantos cancelamentos seguidos, o próximo reparse vai até o fim.
    pub max_consecutive: u32,
}

impl CancelPolicy {
    /// Cancela assim que surge uma revisão mais nova (sem proteção).
    pub const ALWAYS: CancelPolicy = CancelPolicy { min_run: Duration::ZERO, max_consecutive: u32::MAX };
    /// Padrão da PoC: deixa terminar o que cabe em ~1 quadro; no máximo 2
    /// cancelamentos seguidos.
    pub const ANTI_STARVATION: CancelPolicy =
        CancelPolicy { min_run: Duration::from_millis(8), max_consecutive: 2 };
}

impl Default for CancelPolicy {
    fn default() -> Self {
        Self::ANTI_STARVATION
    }
}

#[derive(Clone, Copy, Debug, Default)]
pub struct WorkerStats {
    pub results: u64,
    pub cancelled_parses: u64,
    pub coalesced_requests: u64,
    /// Vezes em que a proteção por custo levou o documento ao modo janela.
    pub slow_degradations: u64,
}

pub struct SyntaxWorker {
    requests: Option<Sender<Request>>,
    results: Receiver<HighlightResult>,
    latest_revision: Arc<AtomicU64>,
    thread: Option<JoinHandle<WorkerStats>>,
}

impl SyntaxWorker {
    pub fn spawn(language: LanguageId) -> Self {
        Self::spawn_with(language, CancelPolicy::default())
    }

    pub fn spawn_with(language: LanguageId, policy: CancelPolicy) -> Self {
        Self::spawn_with_budget(language, policy, HighlightBudget::default())
    }

    pub fn spawn_with_budget(language: LanguageId, policy: CancelPolicy, budget: HighlightBudget) -> Self {
        let (request_tx, request_rx) = channel::<Request>();
        let (result_tx, result_rx) = channel::<HighlightResult>();
        let latest_revision = Arc::new(AtomicU64::new(0));
        let latest = Arc::clone(&latest_revision);
        let thread = std::thread::Builder::new()
            .name(format!("orka-syntax-{}", language.name()))
            .spawn(move || {
                set_current_thread_qos(QosClass::UserInitiated);
                worker_loop(language, policy, budget, request_rx, result_tx, latest)
            })
            .expect("criar thread do parser");
        Self { requests: Some(request_tx), results: result_rx, latest_revision, thread: Some(thread) }
    }

    /// Caminho da tecla: uma escrita atômica e um envio por canal. Não bloqueia.
    pub fn send(&self, revision: Revision, request: Request) {
        self.latest_revision.store(revision, Ordering::Release);
        if let Some(requests) = &self.requests {
            // Se o worker morreu, não há o que fazer na thread principal.
            let _ = requests.send(request);
        }
    }

    pub fn try_recv(&self) -> Option<HighlightResult> {
        // Vazio ou desconectado: nada a aplicar neste quadro.
        self.results.try_recv().ok()
    }

    /// Espera bloqueante: só para testes e para o harness.
    pub fn recv_timeout(&self, timeout: Duration) -> Option<HighlightResult> {
        self.results.recv_timeout(timeout).ok()
    }

    pub fn shutdown(mut self) -> WorkerStats {
        self.requests = None;
        self.thread.take().map(|thread| thread.join().expect("worker")).unwrap_or_default()
    }
}

impl Drop for SyntaxWorker {
    fn drop(&mut self) {
        self.requests = None;
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

/// Classe de QoS do macOS para uma thread. A thread principal de um app AppKit
/// roda como `UserInteractive`; o parser, como `UserInitiated` (resultado que o
/// usuário espera ver logo, mas que não pode disputar com a tecla).
#[derive(Clone, Copy, Debug)]
pub enum QosClass {
    UserInteractive,
    UserInitiated,
}

/// Define a QoS da thread atual (no macOS; sem efeito em outros sistemas).
pub fn set_current_thread_qos(class: QosClass) {
    #[cfg(target_os = "macos")]
    {
        unsafe extern "C" {
            fn pthread_set_qos_class_self_np(qos_class: u32, relative_priority: i32) -> i32;
        }
        let value = match class {
            QosClass::UserInteractive => 0x21,
            QosClass::UserInitiated => 0x19,
        };
        // SAFETY: função do libSystem sem pré-condições além de um valor de QoS
        // válido; age só sobre a thread que a chama.
        let _ = unsafe { pthread_set_qos_class_self_np(value, 0) };
    }
    #[cfg(not(target_os = "macos"))]
    let _ = class;
}

fn worker_loop(
    language: LanguageId,
    policy: CancelPolicy,
    budget: HighlightBudget,
    requests: Receiver<Request>,
    results: Sender<HighlightResult>,
    latest_revision: Arc<AtomicU64>,
) -> WorkerStats {
    let mut stats = WorkerStats::default();
    // Árvore do documento inteiro: só existe no modo completo. Sair do modo
    // completo a descarta, devolvendo a memória.
    let mut full: Option<SyntaxState> = None;
    let mut mode: Option<HighlightMode> = None;
    // A gramática não reconheceu o documento ao abrir: desligado até reabrir.
    let mut grammar_disabled = false;
    let mut errors_checked = false;
    // Proteção por custo: reparses lentos seguidos → janela até ficar ocioso.
    let mut slow_streak = 0u32;
    let mut slow_degraded = false;
    let mut retry_idle = budget.slow_retry_idle;
    let mut current: Option<(Snapshot, Range<usize>)> = None;
    let mut needs_parse = true;
    let mut timing = WorkerTiming::default();
    let mut consecutive_cancellations = 0u32;
    loop {
        let mut pending = Vec::new();
        if slow_degraded {
            match requests.recv_timeout(retry_idle) {
                Ok(first) => pending.push(first),
                Err(RecvTimeoutError::Timeout) => {
                    // Usuário parado: tenta o modo completo de novo (um parse do
                    // zero, fora da digitação).
                    slow_degraded = false;
                    slow_streak = 0;
                    retry_idle = (retry_idle * 2).min(budget.slow_retry_max);
                }
                Err(RecvTimeoutError::Disconnected) => break,
            }
        } else {
            match requests.recv() {
                Ok(first) => pending.push(first),
                Err(_) => break,
            }
        }
        // Coalescência: tudo o que chegou enquanto estávamos ocupados vira um
        // único reparse, na revisão mais recente.
        while let Ok(more) = requests.try_recv() {
            pending.push(more);
        }
        stats.coalesced_requests += pending.len().saturating_sub(1) as u64;
        timing.requests += pending.len();
        let edit_start = Instant::now();
        for request in pending {
            match request {
                Request::Edit { snapshot, edit, viewport } => {
                    if let Some(state) = full.as_mut() {
                        state.edit(&edit);
                    }
                    needs_parse = true;
                    current = Some((snapshot, viewport));
                }
                Request::Viewport { snapshot, viewport } => current = Some((snapshot, viewport)),
            }
        }
        timing.tree_edit += edit_start.elapsed();
        let Some((snapshot, viewport)) = current.as_ref() else { continue };
        let target = snapshot.revision();

        // Orçamento: reavaliado a cada pedido (colar pode cruzar um limite).
        let (next, why) = if grammar_disabled {
            (HighlightMode::Off, DegradeReason::GrammarErrors)
        } else {
            match budget.mode_for(language, snapshot.byte_len(), mode) {
                (HighlightMode::Full, _) if slow_degraded => {
                    (HighlightMode::Window, DegradeReason::SlowReparse)
                }
                other => other,
            }
        };
        if mode != Some(next) {
            full = (next == HighlightMode::Full).then(|| SyntaxState::new(language));
            needs_parse = true;
            mode = Some(next);
        }
        let mut reason = if next == HighlightMode::Full { DegradeReason::None } else { why };

        let started = Instant::now();
        let may_cancel = consecutive_cancellations < policy.max_consecutive;
        let mut superseded = || {
            may_cancel
                && latest_revision.load(Ordering::Acquire) > target
                && started.elapsed() >= policy.min_run
        };
        let (spans, has_error) = match next {
            HighlightMode::Full => {
                let state = full.as_mut().expect("árvore do modo completo");
                if needs_parse || !state.has_tree() {
                    let incremental = state.has_tree();
                    match state.parse_cancellable(snapshot, &mut superseded) {
                        ParseOutcome::Done(parse) => {
                            timing.parse_host = parse.host;
                            timing.parse_injections = parse.injections;
                            needs_parse = false;
                            consecutive_cancellations = 0;
                            if incremental && parse.host >= budget.slow_reparse {
                                slow_streak += 1;
                            } else if incremental {
                                slow_streak = 0;
                            }
                        }
                        ParseOutcome::Cancelled => {
                            stats.cancelled_parses += 1;
                            consecutive_cancellations += 1;
                            continue;
                        }
                    }
                    // Proteção 1: gramática que não reconhece o arquivo. Medido
                    // uma vez, no primeiro parse completo (ao abrir); erros
                    // transitórios da digitação não desligam o destaque.
                    if !errors_checked {
                        errors_checked = true;
                        if state.error_fraction() > budget.error_fraction_limit {
                            grammar_disabled = true;
                            full = None;
                            mode = Some(HighlightMode::Off);
                            reason = DegradeReason::GrammarErrors;
                        }
                    }
                }
                if slow_streak >= budget.slow_reparse_count && !grammar_disabled {
                    // Proteção 3: o incremental não está reaproveitando a árvore.
                    // Este resultado ainda sai da árvore completa; os próximos
                    // vêm da janela até o usuário ficar ocioso.
                    slow_degraded = true;
                    slow_streak = 0;
                    stats.slow_degradations += 1;
                }
                match full.as_mut() {
                    Some(state) => {
                        let start = Instant::now();
                        let spans = state.highlight(snapshot, viewport.clone());
                        timing.highlight = start.elapsed();
                        (spans, state.any_error())
                    }
                    None => (Vec::new(), false),
                }
            }
            HighlightMode::Window => {
                let window = snapshot.char_safe_range(budget.window_for(
                    viewport,
                    snapshot.byte_len(),
                    |byte| snapshot.line_start_of_byte(byte),
                ));
                let piece = Document::new(&snapshot.slice_to_string(window.clone())).snapshot();
                let mut state = SyntaxState::new(language);
                match state.parse_cancellable(&piece, &mut superseded) {
                    ParseOutcome::Done(parse) => {
                        timing.parse_host = parse.host;
                        timing.parse_injections = parse.injections;
                        consecutive_cancellations = 0;
                    }
                    ParseOutcome::Cancelled => {
                        stats.cancelled_parses += 1;
                        consecutive_cancellations += 1;
                        continue;
                    }
                }
                let local = viewport.start.clamp(window.start, window.end) - window.start
                    ..viewport.end.clamp(window.start, window.end) - window.start;
                let start = Instant::now();
                let mut spans = state.highlight(&piece, local);
                timing.highlight = start.elapsed();
                for span in &mut spans {
                    span.start += window.start;
                    span.end += window.start;
                }
                (spans, state.host_has_error())
            }
            HighlightMode::Off => (Vec::new(), false),
        };
        timing.finished_at = Some(Instant::now());
        let info = ResultInfo { mode: mode.unwrap_or_default(), reason, has_error };
        let result =
            HighlightResult { revision: target, viewport: viewport.clone(), spans, timing, info };
        timing = WorkerTiming::default();
        stats.results += 1;
        if results.send(result).is_err() {
            break;
        }
    }
    stats
}

/// Proteção 2 (resultados destrutivos): um resultado calculado sobre uma árvore
/// com erro que deixaria o viewport com menos da metade dos bytes com estilo que
/// a tela já mostra é trocado pelos estilos anteriores, deslocados até a revisão
/// dele. Assim a revisão avança (nada fica esperando) e a cor não some.
pub const GUARD_MIN_STYLED_BYTES: usize = 64;
/// Depois de tantos resultados protegidos seguidos, o próximo é aceito como
/// vier: a proteção não pode prender a tela num estado antigo.
pub const GUARD_MAX_CONSECUTIVE: u32 = 3;

/// Estado de estilos na thread principal: o último resultado aceito e as
/// edições feitas desde a revisão dele. Os spans exibidos são os do resultado,
/// deslocados por essas edições, até o próximo resultado chegar (sem "piscar").
#[derive(Default)]
pub struct StyleView {
    displayed: Option<HighlightResult>,
    pending_edits: VecDeque<(Revision, InputEdit)>,
    rejected_stale: u64,
    accepted: u64,
    guarded: u64,
    consecutive_guarded: u32,
}

/// Buffers reaproveitados entre quadros pela conversão UTF-16.
#[derive(Default)]
pub struct Utf16Scratch {
    spans: Vec<StyleSpan>,
    line_spans: Vec<StyleSpan>,
    line: String,
}

fn styled_bytes(spans: &[StyleSpan]) -> usize {
    spans.iter().map(|span| span.end.saturating_sub(span.start)).sum()
}

impl StyleView {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn record_edit(&mut self, revision: Revision, edit: InputEdit) {
        self.pending_edits.push_back((revision, edit));
    }

    /// Aceita um resultado **só se for mais novo** que o exibido. Resultados de
    /// revisões antigas nunca substituem um mais novo.
    pub fn accept(&mut self, mut result: HighlightResult) -> bool {
        if let Some(displayed) = &self.displayed
            && result.revision <= displayed.revision
        {
            self.rejected_stale += 1;
            return false;
        }
        let revision = result.revision;
        if let Some(previous) = self.protect_from(&result) {
            result.spans = previous;
            self.guarded += 1;
            self.consecutive_guarded += 1;
        } else {
            self.consecutive_guarded = 0;
        }
        while self.pending_edits.front().is_some_and(|(r, _)| *r <= revision) {
            self.pending_edits.pop_front();
        }
        self.displayed = Some(result);
        self.accepted += 1;
        true
    }

    /// Os estilos exibidos, deslocados até a revisão de `result`, quando
    /// `result` seria destrutivo e deve ser substituído por eles.
    fn protect_from(&self, result: &HighlightResult) -> Option<Vec<StyleSpan>> {
        let displayed = self.displayed.as_ref()?;
        let applies = result.info.has_error
            && result.info.mode != HighlightMode::Off
            && result.info.mode == displayed.info.mode
            && self.consecutive_guarded < GUARD_MAX_CONSECUTIVE;
        if !applies {
            return None;
        }
        let mut previous = displayed.spans.clone();
        for (_, edit) in self.pending_edits.iter().take_while(|(r, _)| *r <= result.revision) {
            shift_spans(&mut previous, edit);
        }
        let mut visible = Vec::new();
        clip_spans(&previous, &result.viewport, &mut visible);
        let before = styled_bytes(&visible);
        clip_spans(&result.spans, &result.viewport, &mut visible);
        let after = styled_bytes(&visible);
        (before >= GUARD_MIN_STYLED_BYTES && after * 2 < before).then_some(previous)
    }

    /// Resultados trocados pelos estilos anteriores pela proteção.
    pub fn guarded(&self) -> u64 {
        self.guarded
    }

    /// Modo e motivo do resultado exibido (para a interface avisar quando o
    /// destaque está degradado).
    pub fn displayed_info(&self) -> Option<ResultInfo> {
        self.displayed.as_ref().map(|result| result.info)
    }

    pub fn displayed_revision(&self) -> Option<Revision> {
        self.displayed.as_ref().map(|result| result.revision)
    }

    pub fn pending_edit_count(&self) -> usize {
        self.pending_edits.len()
    }

    pub fn rejected_stale(&self) -> u64 {
        self.rejected_stale
    }

    pub fn accepted(&self) -> u64 {
        self.accepted
    }

    /// Spans para desenhar `viewport` (coordenadas da revisão atual): os do
    /// último resultado, deslocados pelas edições pendentes, recortados.
    pub fn viewport_spans(&self, viewport: &Range<usize>, out: &mut Vec<StyleSpan>) {
        out.clear();
        let Some(displayed) = &self.displayed else { return };
        if self.pending_edits.is_empty() {
            clip_spans(&displayed.spans, viewport, out);
            return;
        }
        let mut shifted = displayed.spans.clone();
        for (_, edit) in &self.pending_edits {
            shift_spans(&mut shifted, edit);
        }
        clip_spans(&shifted, viewport, out);
    }

    /// Estilos das linhas visíveis `lines` em UTF-16, para o `NSAttributedString`.
    /// Conversão na thread principal, linha a linha, a partir dos spans em bytes
    /// (núcleo continua em bytes). Escreve em `out` quádruplas `[linha relativa
    /// a lines.start, início UTF-16, comprimento UTF-16, estilo]`.
    pub fn visible_lines_utf16(
        &self,
        snapshot: &Snapshot,
        lines: Range<usize>,
        scratch: &mut Utf16Scratch,
        out: &mut Vec<u32>,
    ) {
        out.clear();
        let last = lines.end.min(snapshot.line_len());
        if lines.start >= last {
            return;
        }
        let bytes = snapshot.line_range(lines.start).start..snapshot.line_range(last - 1).end;
        self.viewport_spans(&bytes, &mut scratch.spans);
        let mut cursor = 0usize;
        for line in lines.start..last {
            let range = snapshot.line_range(line);
            // Spans ordenados: avança um cursor em vez de buscar por linha.
            while cursor < scratch.spans.len() && scratch.spans[cursor].end <= range.start {
                cursor += 1;
            }
            clip_spans(&scratch.spans[cursor..], &range, &mut scratch.line_spans);
            if scratch.line_spans.is_empty() {
                continue;
            }
            snapshot.line_text_into(line, &mut scratch.line);
            let index = (line - lines.start) as u32;
            utf16_line_runs(index, range.start, &scratch.line, &scratch.line_spans, out);
        }
    }
}

/// Fachada usada pelo harness: worker + estado da thread principal.
pub struct SyntaxClient {
    pub worker: SyntaxWorker,
    pub view: StyleView,
}

impl SyntaxClient {
    pub fn open(language: LanguageId, snapshot: Snapshot, viewport: Range<usize>) -> Self {
        Self::open_with(language, CancelPolicy::default(), snapshot, viewport)
    }

    pub fn open_with(
        language: LanguageId,
        policy: CancelPolicy,
        snapshot: Snapshot,
        viewport: Range<usize>,
    ) -> Self {
        Self::open_with_budget(language, policy, HighlightBudget::default(), snapshot, viewport)
    }

    pub fn open_with_budget(
        language: LanguageId,
        policy: CancelPolicy,
        budget: HighlightBudget,
        snapshot: Snapshot,
        viewport: Range<usize>,
    ) -> Self {
        let worker = SyntaxWorker::spawn_with_budget(language, policy, budget);
        let revision = snapshot.revision();
        worker.send(revision, Request::Viewport { snapshot, viewport });
        Self { worker, view: StyleView::new() }
    }

    /// Custo na thread principal por edição (C4.1), além de editar a rope e
    /// criar o snapshot: registrar a edição e enviar ao worker.
    pub fn did_edit(&mut self, snapshot: Snapshot, edit: InputEdit, viewport: Range<usize>) {
        let revision = snapshot.revision();
        self.view.record_edit(revision, edit);
        self.worker.send(revision, Request::Edit { snapshot, edit, viewport });
    }

    pub fn did_scroll(&mut self, snapshot: Snapshot, viewport: Range<usize>) {
        let revision = snapshot.revision();
        self.worker.send(revision, Request::Viewport { snapshot, viewport });
    }

    /// Chamado a cada quadro: aceita os resultados que chegaram, sem esperar.
    pub fn poll(&mut self) -> bool {
        let mut changed = false;
        while let Some(result) = self.worker.try_recv() {
            changed |= self.view.accept(result);
        }
        changed
    }

    /// Espera até um resultado de revisão ≥ `revision` ser aceito (harness/testes).
    pub fn wait_for(&mut self, revision: Revision, timeout: Duration) -> Option<Instant> {
        let deadline = Instant::now() + timeout;
        loop {
            if self.view.displayed_revision().is_some_and(|r| r >= revision) {
                return self.view.displayed.as_ref().and_then(|d| d.timing.finished_at);
            }
            let remaining = deadline.checked_duration_since(Instant::now())?;
            let result = self.worker.recv_timeout(remaining)?;
            self.view.accept(result);
        }
    }

    pub fn displayed(&self) -> Option<&HighlightResult> {
        self.view.displayed.as_ref()
    }
}
