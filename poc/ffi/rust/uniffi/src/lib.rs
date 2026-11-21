//! PoC-2, opção B — UniFFI (MPL-2.0).
//!
//! Bindings Swift gerados automaticamente a partir destas anotações.
//! Não há `unsafe` neste arquivo: o código inseguro fica no runtime do UniFFI
//! e no código gerado.

use std::sync::{Arc, Mutex};

use poc_ffi_core::{EditError, EditorDocument, spawn_background_events};

uniffi::setup_scaffolding!();

#[derive(Debug, uniffi::Error)]
pub enum EditFailure {
    OffsetOutOfBounds { offset: u64, length: u64 },
    NotCharacterBoundary { offset: u64 },
    InvalidRange { start: u64, end: u64 },
}

impl std::fmt::Display for EditFailure {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(formatter, "{self:?}")
    }
}

impl std::error::Error for EditFailure {}

impl From<EditError> for EditFailure {
    fn from(error: EditError) -> Self {
        match error {
            EditError::OffsetOutOfBounds { offset, length } => {
                Self::OffsetOutOfBounds { offset: offset as u64, length: length as u64 }
            }
            EditError::NotCharacterBoundary { offset } => Self::NotCharacterBoundary { offset: offset as u64 },
            EditError::InvalidRange { start, end } => Self::InvalidRange { start: start as u64, end: end as u64 },
        }
    }
}

#[derive(uniffi::Record)]
pub struct StyleSpanRecord {
    pub start_byte: u32,
    pub length_bytes: u32,
    pub style: u8,
}

/// Mesmo formato plano do C ABI. O UniFFI serializa e o Swift desserializa
/// cada campo: aqui está o custo que a PoC quer medir.
#[derive(uniffi::Record)]
pub struct ViewportRecord {
    pub revision: u64,
    pub first_line: u32,
    pub text: String,
    pub line_starts: Vec<u32>,
    pub spans: Vec<StyleSpanRecord>,
}

/// Objetos UniFFI são compartilhados via `Arc` e os métodos recebem `&self`.
/// Por isso o estado mutável precisa de um `Mutex`, mesmo que na prática só a
/// thread principal o use. É uma consequência do modelo do UniFFI.
#[derive(uniffi::Object)]
pub struct Document {
    inner: Mutex<EditorDocument>,
}

#[uniffi::export]
impl Document {
    #[uniffi::constructor]
    pub fn new(text: String) -> Arc<Self> {
        Arc::new(Self { inner: Mutex::new(EditorDocument::new(&text)) })
    }

    pub fn revision(&self) -> u64 {
        self.inner.lock().unwrap().revision()
    }

    pub fn insert(&self, byte_offset: u64, text: String) -> Result<u64, EditFailure> {
        Ok(self.inner.lock().unwrap().insert(byte_offset as usize, &text)?)
    }

    pub fn delete(&self, start: u64, end: u64) -> Result<u64, EditFailure> {
        Ok(self.inner.lock().unwrap().delete(start as usize, end as usize)?)
    }

    pub fn viewport(&self, first_line: u32, line_count: u32) -> ViewportRecord {
        let data = self.inner.lock().unwrap().viewport(first_line as usize, line_count as usize);
        ViewportRecord {
            revision: data.revision,
            first_line: data.first_line,
            text: data.text,
            line_starts: data.line_starts,
            spans: data
                .spans
                .into_iter()
                .map(|span| StyleSpanRecord {
                    start_byte: span.start_byte,
                    length_bytes: span.length_bytes,
                    style: span.style as u8,
                })
                .collect(),
        }
    }
}

/// Variante otimizada: o texto continua `String`, mas inícios de linha e spans
/// vão empacotados em bytes (little-endian), em vez de um registro por span.
#[derive(uniffi::Record)]
pub struct PackedViewportRecord {
    pub revision: u64,
    pub text: String,
    /// `line_count` × u32, seguidos de `span_count` × (u32 início, u32 tamanho, u8 estilo).
    pub packed: Vec<u8>,
    pub line_count: u32,
    pub span_count: u32,
}

#[uniffi::export]
impl Document {
    pub fn packed_viewport(&self, first_line: u32, line_count: u32) -> PackedViewportRecord {
        let data = self.inner.lock().unwrap().viewport(first_line as usize, line_count as usize);
        let mut packed = Vec::with_capacity(data.line_starts.len() * 4 + data.spans.len() * 9);
        for start in &data.line_starts {
            packed.extend_from_slice(&start.to_le_bytes());
        }
        for span in &data.spans {
            packed.extend_from_slice(&span.start_byte.to_le_bytes());
            packed.extend_from_slice(&span.length_bytes.to_le_bytes());
            packed.push(span.style as u8);
        }
        PackedViewportRecord {
            revision: data.revision,
            text: data.text,
            packed,
            line_count: data.line_starts.len() as u32,
            span_count: data.spans.len() as u32,
        }
    }
}

/// Implementado em Swift, chamado pelo Rust a partir de outra thread.
#[uniffi::export(callback_interface)]
pub trait EventListener: Send + Sync {
    fn on_event(&self, sequence: u32, sent_nanoseconds: u64);
}

#[uniffi::export]
pub fn start_background_events(event_count: u32, listener: Box<dyn EventListener>) {
    spawn_background_events(event_count, move |sequence, sent| listener.on_event(sequence, sent));
}
