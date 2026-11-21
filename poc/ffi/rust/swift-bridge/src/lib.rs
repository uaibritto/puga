//! PoC-2, opção C — swift-bridge (MIT/Apache-2.0).
//!
//! Limitações encontradas na versão 0.1.59 (ver tabela de tipos do crate):
//! - `&[T]` não é suportado: os vetores atravessam como `Vec<T>` (RustVec no
//!   Swift), transferindo a posse sem copiar.
//! - Closures Swift → Rust não são suportadas: o callback de eventos usa um
//!   tipo opaco Swift (`extern "Swift"`), que precisa de `unsafe impl Send`.

use poc_ffi_core::{EditorDocument, ViewportData, spawn_background_events};

#[swift_bridge::bridge]
mod ffi {
    extern "Rust" {
        type BridgeDocument;

        #[swift_bridge(init)]
        fn new(text: &str) -> BridgeDocument;
        fn revision(&self) -> u64;
        fn insert(&mut self, byte_offset: usize, text: &str) -> Option<u64>;
        fn delete(&mut self, start: usize, end: usize) -> Option<u64>;
        fn viewport(&self, first_line: usize, line_count: usize) -> BridgeViewport;
    }

    // Um bloco por tipo: com dois tipos no mesmo bloco, `&self` fica ambíguo.
    extern "Rust" {
        type BridgeViewport;

        fn viewport_revision(self: &BridgeViewport) -> u64;
        fn text(self: &BridgeViewport) -> &str;
        fn take_line_starts(self: &mut BridgeViewport) -> Vec<u32>;
        // Spans empacotados em trincas (início, tamanho, estilo).
        fn take_packed_spans(self: &mut BridgeViewport) -> Vec<u32>;
    }

    extern "Rust" {
        fn start_background_events(event_count: u32, listener: SwiftEventListener);
    }

    extern "Swift" {
        type SwiftEventListener;

        fn on_event(self: &SwiftEventListener, sequence: u32, sent_nanoseconds: u64);
    }
}

pub struct BridgeDocument(EditorDocument);

impl BridgeDocument {
    fn new(text: &str) -> Self {
        Self(EditorDocument::new(text))
    }

    fn revision(&self) -> u64 {
        self.0.revision()
    }

    /// `Result` com erro tipado exigiria um enum transparente; para a PoC basta `Option`.
    fn insert(&mut self, byte_offset: usize, text: &str) -> Option<u64> {
        self.0.insert(byte_offset, text).ok()
    }

    fn delete(&mut self, start: usize, end: usize) -> Option<u64> {
        self.0.delete(start, end).ok()
    }

    fn viewport(&self, first_line: usize, line_count: usize) -> BridgeViewport {
        BridgeViewport(self.0.viewport(first_line, line_count))
    }
}

pub struct BridgeViewport(ViewportData);

impl BridgeViewport {
    fn viewport_revision(&self) -> u64 {
        self.0.revision
    }

    fn text(&self) -> &str {
        &self.0.text
    }

    fn take_line_starts(&mut self) -> Vec<u32> {
        std::mem::take(&mut self.0.line_starts)
    }

    fn take_packed_spans(&mut self) -> Vec<u32> {
        self.0.spans.iter().flat_map(|span| [span.start_byte, span.length_bytes, span.style as u32]).collect()
    }
}

/// O tipo Swift gerado não é `Send`. O adaptador Swift garante que o objeto
/// pode ser chamado de qualquer thread (é imutável e `Sendable`).
struct SendableListener(ffi::SwiftEventListener);
// SAFETY: o contrato do adaptador Swift (`SwiftEventListener` é `Sendable`).
// O compilador não consegue verificar isso através da fronteira.
unsafe impl Send for SendableListener {}

fn start_background_events(event_count: u32, listener: ffi::SwiftEventListener) {
    let listener = SendableListener(listener);
    spawn_background_events(event_count, move |sequence, sent| {
        let listener = &listener;
        listener.0.on_event(sequence, sent);
    });
}
