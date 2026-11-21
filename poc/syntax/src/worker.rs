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
use std::sync::mpsc::{Receiver, Sender, channel};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use tree_sitter::InputEdit;

use crate::language::LanguageId;
use crate::styles::{StyleSpan, clip_spans, shift_spans};
use crate::syntax::{ParseOutcome, SyntaxState};
use crate::text::{Revision, Snapshot};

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

/// Estilos do viewport calculados para uma revisão.
#[derive(Clone, Debug)]
pub struct HighlightResult {
    pub revision: Revision,
    pub viewport: Range<usize>,
    pub spans: Vec<StyleSpan>,
    pub timing: WorkerTiming,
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
        let (request_tx, request_rx) = channel::<Request>();
        let (result_tx, result_rx) = channel::<HighlightResult>();
        let latest_revision = Arc::new(AtomicU64::new(0));
        let latest = Arc::clone(&latest_revision);
        let thread = std::thread::Builder::new()
            .name(format!("orka-syntax-{}", language.name()))
            .spawn(move || {
                set_current_thread_qos(QosClass::UserInitiated);
                worker_loop(language, policy, request_rx, result_tx, latest)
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
    requests: Receiver<Request>,
    results: Sender<HighlightResult>,
    latest_revision: Arc<AtomicU64>,
) -> WorkerStats {
    let mut state = SyntaxState::new(language);
    let mut stats = WorkerStats::default();
    let mut current: Option<(Snapshot, Range<usize>)> = None;
    let mut needs_parse = true;
    let mut timing = WorkerTiming::default();
    let mut consecutive_cancellations = 0u32;
    while let Ok(first) = requests.recv() {
        // Coalescência: tudo o que chegou enquanto estávamos ocupados vira um
        // único reparse, na revisão mais recente.
        let mut pending = vec![first];
        while let Ok(more) = requests.try_recv() {
            pending.push(more);
        }
        stats.coalesced_requests += pending.len() as u64 - 1;
        timing.requests += pending.len();
        let edit_start = Instant::now();
        for request in pending {
            match request {
                Request::Edit { snapshot, edit, viewport } => {
                    state.edit(&edit);
                    needs_parse = true;
                    current = Some((snapshot, viewport));
                }
                Request::Viewport { snapshot, viewport } => current = Some((snapshot, viewport)),
            }
        }
        timing.tree_edit += edit_start.elapsed();
        let Some((snapshot, viewport)) = current.as_ref() else { continue };
        let target = snapshot.revision();
        if needs_parse || !state.has_tree() {
            let started = Instant::now();
            let may_cancel = consecutive_cancellations < policy.max_consecutive;
            let mut superseded = || {
                may_cancel
                    && latest_revision.load(Ordering::Acquire) > target
                    && started.elapsed() >= policy.min_run
            };
            match state.parse_cancellable(snapshot, &mut superseded) {
                ParseOutcome::Done(parse) => {
                    timing.parse_host = parse.host;
                    timing.parse_injections = parse.injections;
                    needs_parse = false;
                    consecutive_cancellations = 0;
                }
                ParseOutcome::Cancelled => {
                    // A edição seguinte já está (ou logo estará) no canal.
                    stats.cancelled_parses += 1;
                    consecutive_cancellations += 1;
                    continue;
                }
            }
        }
        let start = Instant::now();
        let spans = state.highlight(snapshot, viewport.clone());
        timing.highlight = start.elapsed();
        timing.finished_at = Some(Instant::now());
        let result =
            HighlightResult { revision: target, viewport: viewport.clone(), spans, timing };
        timing = WorkerTiming::default();
        stats.results += 1;
        if results.send(result).is_err() {
            break;
        }
    }
    stats
}

/// Estado de estilos na thread principal: o último resultado aceito e as
/// edições feitas desde a revisão dele. Os spans exibidos são os do resultado,
/// deslocados por essas edições, até o próximo resultado chegar (sem "piscar").
#[derive(Default)]
pub struct StyleView {
    displayed: Option<HighlightResult>,
    pending_edits: VecDeque<(Revision, InputEdit)>,
    rejected_stale: u64,
    accepted: u64,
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
    pub fn accept(&mut self, result: HighlightResult) -> bool {
        if let Some(displayed) = &self.displayed
            && result.revision <= displayed.revision
        {
            self.rejected_stale += 1;
            return false;
        }
        let revision = result.revision;
        while self.pending_edits.front().is_some_and(|(r, _)| *r <= revision) {
            self.pending_edits.pop_front();
        }
        self.displayed = Some(result);
        self.accepted += 1;
        true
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
        let worker = SyntaxWorker::spawn_with(language, policy);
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
