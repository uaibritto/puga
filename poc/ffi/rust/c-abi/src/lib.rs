//! PoC-2, opção A — C ABI escrito à mão.
//!
//! Contrato (ver `swift/c/orka_ffi.h`, que espelha este arquivo):
//! - Todo ponteiro recebido é verificado contra nulo.
//! - Todo texto recebido é validado como UTF-8.
//! - Nenhum pânico atravessa a fronteira: o núcleo devolve `Result`, e o
//!   perfil release usa `panic = "abort"`.
//! - Quem cria libera: cada `*_create` tem um `*_destroy` correspondente.
//!
//! Todo `unsafe` deste arquivo está aqui por necessidade da fronteira C e
//! tem um comentário `SAFETY` explicando a premissa.

use std::ffi::c_void;
use std::ptr;

use poc_ffi_core::{EditError, EditorDocument, StyleSpan, ViewportData, spawn_background_events};

#[repr(i32)]
pub enum OrkaStatus {
    Ok = 0,
    NullPointer = 1,
    InvalidUtf8 = 2,
    OffsetOutOfBounds = 3,
    NotCharacterBoundary = 4,
    InvalidRange = 5,
}

impl From<EditError> for OrkaStatus {
    fn from(error: EditError) -> Self {
        match error {
            EditError::OffsetOutOfBounds { .. } => Self::OffsetOutOfBounds,
            EditError::NotCharacterBoundary { .. } => Self::NotCharacterBoundary,
            EditError::InvalidRange { .. } => Self::InvalidRange,
        }
    }
}

/// Tipo opaco para o C: o Swift só vê um ponteiro.
pub struct OrkaDocument(EditorDocument);
pub struct OrkaViewport(ViewportData);

#[repr(C)]
pub struct OrkaViewportView {
    pub revision: u64,
    pub first_line: u32,
    pub text: *const u8,
    pub text_length: usize,
    pub line_starts: *const u32,
    pub line_count: usize,
    pub spans: *const StyleSpan,
    pub span_count: usize,
}

/// # Safety
/// `bytes` deve apontar para `length` bytes legíveis, ou ser nulo com `length == 0`.
unsafe fn utf8_argument<'a>(bytes: *const u8, length: usize) -> Result<&'a str, OrkaStatus> {
    if length == 0 {
        return Ok("");
    }
    if bytes.is_null() {
        return Err(OrkaStatus::NullPointer);
    }
    // SAFETY: garantido pelo chamador (contrato do cabeçalho).
    let slice = unsafe { std::slice::from_raw_parts(bytes, length) };
    std::str::from_utf8(slice).map_err(|_| OrkaStatus::InvalidUtf8)
}

/// Devolve nulo se o texto não for UTF-8 válido.
///
/// # Safety
/// Ver `utf8_argument`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_document_create(text: *const u8, text_length: usize) -> *mut OrkaDocument {
    // SAFETY: repassa o contrato do chamador.
    match unsafe { utf8_argument(text, text_length) } {
        Ok(text) => Box::into_raw(Box::new(OrkaDocument(EditorDocument::new(text)))),
        Err(_) => ptr::null_mut(),
    }
}

/// # Safety
/// `document` deve ter vindo de `orka_document_create` e não ter sido liberado.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_document_destroy(document: *mut OrkaDocument) {
    if !document.is_null() {
        // SAFETY: o ponteiro veio de `Box::into_raw` e é liberado uma única vez.
        drop(unsafe { Box::from_raw(document) });
    }
}

/// # Safety
/// `document` válido ou nulo.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_document_revision(document: *const OrkaDocument) -> u64 {
    // SAFETY: ponteiro válido ou nulo, pelo contrato.
    unsafe { document.as_ref() }.map_or(0, |document| document.0.revision())
}

/// # Safety
/// `document` válido ou nulo; `text` conforme `utf8_argument`; `out_revision` válido ou nulo.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_document_insert(
    document: *mut OrkaDocument,
    byte_offset: usize,
    text: *const u8,
    text_length: usize,
    out_revision: *mut u64,
) -> OrkaStatus {
    // SAFETY: ponteiro válido ou nulo, e sem outra referência viva (contrato).
    let Some(document) = (unsafe { document.as_mut() }) else { return OrkaStatus::NullPointer };
    // SAFETY: repassa o contrato do chamador.
    let text = match unsafe { utf8_argument(text, text_length) } {
        Ok(text) => text,
        Err(status) => return status,
    };
    match document.0.insert(byte_offset, text) {
        Ok(revision) => {
            // SAFETY: ponteiro de saída válido ou nulo.
            if let Some(out) = unsafe { out_revision.as_mut() } {
                *out = revision;
            }
            OrkaStatus::Ok
        }
        Err(error) => error.into(),
    }
}

/// # Safety
/// `document` válido ou nulo; `out_revision` válido ou nulo.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_document_delete(
    document: *mut OrkaDocument,
    start: usize,
    end: usize,
    out_revision: *mut u64,
) -> OrkaStatus {
    // SAFETY: ponteiro válido ou nulo, e sem outra referência viva (contrato).
    let Some(document) = (unsafe { document.as_mut() }) else { return OrkaStatus::NullPointer };
    match document.0.delete(start, end) {
        Ok(revision) => {
            // SAFETY: ponteiro de saída válido ou nulo.
            if let Some(out) = unsafe { out_revision.as_mut() } {
                *out = revision;
            }
            OrkaStatus::Ok
        }
        Err(error) => error.into(),
    }
}

/// O viewport é um objeto próprio, liberado com `orka_viewport_destroy`.
/// Os ponteiros de `orka_viewport_view` valem enquanto ele existir.
///
/// # Safety
/// `document` válido ou nulo.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_document_viewport(
    document: *const OrkaDocument,
    first_line: usize,
    line_count: usize,
) -> *mut OrkaViewport {
    // SAFETY: ponteiro válido ou nulo, pelo contrato.
    match unsafe { document.as_ref() } {
        Some(document) => Box::into_raw(Box::new(OrkaViewport(document.0.viewport(first_line, line_count)))),
        None => ptr::null_mut(),
    }
}

/// # Safety
/// `viewport` deve ser válido (não nulo) e continuar vivo enquanto a view for usada.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_viewport_view(viewport: *const OrkaViewport) -> OrkaViewportView {
    // SAFETY: ponteiro válido, pelo contrato.
    let data = &unsafe { &*viewport }.0;
    OrkaViewportView {
        revision: data.revision,
        first_line: data.first_line,
        text: data.text.as_ptr(),
        text_length: data.text.len(),
        line_starts: data.line_starts.as_ptr(),
        line_count: data.line_starts.len(),
        spans: data.spans.as_ptr(),
        span_count: data.spans.len(),
    }
}

/// # Safety
/// `viewport` deve ter vindo de `orka_document_viewport` e não ter sido liberado.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn orka_viewport_destroy(viewport: *mut OrkaViewport) {
    if !viewport.is_null() {
        // SAFETY: o ponteiro veio de `Box::into_raw` e é liberado uma única vez.
        drop(unsafe { Box::from_raw(viewport) });
    }
}

pub type OrkaEventCallback = extern "C" fn(context: *mut c_void, sequence: u32, sent_nanoseconds: u64);
pub type OrkaReleaseCallback = extern "C" fn(context: *mut c_void);

/// O contexto do Swift atravessa para outra thread. O Rust não o lê; só o
/// devolve aos callbacks. O Swift é responsável por ele ser seguro entre threads.
struct ForeignContext(*mut c_void);
// SAFETY: o ponteiro é opaco para o Rust; o contrato do cabeçalho exige que o
// contexto e os callbacks aceitem ser chamados de qualquer thread.
unsafe impl Send for ForeignContext {}

/// Chama `on_event` `event_count` vezes a partir de uma thread do Rust e depois
/// `release` uma única vez.
#[unsafe(no_mangle)]
pub extern "C" fn orka_spawn_background_events(
    event_count: u32,
    on_event: OrkaEventCallback,
    release: OrkaReleaseCallback,
    context: *mut c_void,
) {
    let context = ForeignContext(context);
    spawn_background_events(event_count, move |sequence, sent| {
        // Captura o wrapper inteiro (e não só o campo) para manter o `Send`.
        let context = &context;
        on_event(context.0, sequence, sent);
        if sequence + 1 == event_count {
            release(context.0);
        }
    });
}
