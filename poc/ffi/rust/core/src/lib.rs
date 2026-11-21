//! PoC-2 — Núcleo mínimo compartilhado pelas três fronteiras testadas.
//!
//! Código descartável. Não é a API do núcleo do Orka.
//!
//! O objetivo é ter um trabalho realista do lado Rust (rope do ADR 0001 e um
//! viewport com estilos), para que a PoC meça o custo da *fronteira*, e não
//! de um núcleo vazio.

use std::fmt;
use std::sync::mpsc;
use std::thread;

use crop::Rope;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EditError {
    OffsetOutOfBounds { offset: usize, length: usize },
    NotCharacterBoundary { offset: usize },
    InvalidRange { start: usize, end: usize },
}

impl fmt::Display for EditError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::OffsetOutOfBounds { offset, length } => {
                write!(formatter, "offset {offset} fora do documento de {length} bytes")
            }
            Self::NotCharacterBoundary { offset } => {
                write!(formatter, "offset {offset} não é fronteira de caractere")
            }
            Self::InvalidRange { start, end } => write!(formatter, "intervalo inválido {start}..{end}"),
        }
    }
}

impl std::error::Error for EditError {}

/// Estilos sintéticos. O highlighter real virá do Tree-sitter (PoC-4); aqui só
/// precisamos de spans com volume e forma realistas.
#[repr(u8)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TokenStyle {
    Keyword = 1,
    String = 2,
    Comment = 3,
    Number = 4,
}

/// `repr(C)`: o binding C entrega o vetor de spans ao Swift sem copiar.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StyleSpan {
    /// Offset em bytes relativo ao início de `ViewportData::text`.
    pub start_byte: u32,
    pub length_bytes: u32,
    pub style: TokenStyle,
}

/// Viewport em formato plano: um único bloco de texto, os inícios de cada
/// linha e todos os spans. Três alocações por viewport, em vez de uma por
/// linha e por span — o formato mais barato de atravessar a fronteira.
#[derive(Debug, Clone, Default)]
pub struct ViewportData {
    pub revision: u64,
    pub first_line: u32,
    pub text: String,
    /// Offset em bytes do início de cada linha em `text`.
    pub line_starts: Vec<u32>,
    pub spans: Vec<StyleSpan>,
}

pub struct EditorDocument {
    rope: Rope,
    revision: u64,
}

impl EditorDocument {
    pub fn new(text: &str) -> Self {
        Self { rope: Rope::from(text), revision: 0 }
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn byte_length(&self) -> usize {
        self.rope.byte_len()
    }

    pub fn line_count(&self) -> usize {
        self.rope.line_of_byte(self.rope.byte_len()) + 1
    }

    fn validate_offset(&self, offset: usize) -> Result<(), EditError> {
        let length = self.rope.byte_len();
        if offset > length {
            return Err(EditError::OffsetOutOfBounds { offset, length });
        }
        if !self.rope.is_char_boundary(offset) {
            return Err(EditError::NotCharacterBoundary { offset });
        }
        Ok(())
    }

    /// Valida antes de editar: o `crop` entra em pânico com offsets inválidos,
    /// e um pânico nunca pode atravessar a fronteira com o Swift.
    pub fn insert(&mut self, byte_offset: usize, text: &str) -> Result<u64, EditError> {
        self.validate_offset(byte_offset)?;
        self.rope.insert(byte_offset, text);
        self.revision += 1;
        Ok(self.revision)
    }

    pub fn delete(&mut self, start: usize, end: usize) -> Result<u64, EditError> {
        if start > end {
            return Err(EditError::InvalidRange { start, end });
        }
        self.validate_offset(start)?;
        self.validate_offset(end)?;
        self.rope.delete(start..end);
        self.revision += 1;
        Ok(self.revision)
    }

    pub fn viewport(&self, first_line: usize, requested_line_count: usize) -> ViewportData {
        let total_lines = self.line_count();
        let first_line = first_line.min(total_lines.saturating_sub(1));
        let last_line = (first_line + requested_line_count).min(total_lines);
        let start_byte = self.rope.byte_of_line(first_line);
        let end_byte =
            if last_line >= total_lines { self.rope.byte_len() } else { self.rope.byte_of_line(last_line) };

        let text = self.rope.byte_slice(start_byte..end_byte).to_string();
        let mut line_starts = Vec::with_capacity(last_line - first_line);
        let mut spans = Vec::new();
        let mut line_start = 0usize;
        for line in text.split_inclusive('\n') {
            line_starts.push(line_start as u32);
            highlight_line(line, line_start as u32, &mut spans);
            line_start += line.len();
        }
        if line_starts.is_empty() {
            line_starts.push(0);
        }
        ViewportData { revision: self.revision, first_line: first_line as u32, text, line_starts, spans }
    }
}

const KEYWORDS: &[&str] = &["fn", "let", "for", "if", "in", "return", "struct", "impl", "match", "type", "mut"];

/// Tokenizador sintético: palavras-chave, strings, comentários `//` e números.
fn highlight_line(line: &str, line_offset: u32, spans: &mut Vec<StyleSpan>) {
    let bytes = line.as_bytes();
    let mut index = 0;
    let mut push = |start: usize, end: usize, style: TokenStyle| {
        spans.push(StyleSpan {
            start_byte: line_offset + start as u32,
            length_bytes: (end - start) as u32,
            style,
        });
    };
    while index < bytes.len() {
        let byte = bytes[index];
        if byte == b'/' && bytes.get(index + 1) == Some(&b'/') {
            let end = line.trim_end_matches('\n').len();
            push(index, end, TokenStyle::Comment);
            return;
        } else if byte == b'"' {
            let end = bytes[index + 1..].iter().position(|&b| b == b'"').map_or(bytes.len(), |p| index + 2 + p);
            push(index, end, TokenStyle::String);
            index = end;
        } else if byte.is_ascii_digit() {
            let end = bytes[index..].iter().position(|b| !b.is_ascii_digit()).map_or(bytes.len(), |p| index + p);
            push(index, end, TokenStyle::Number);
            index = end;
        } else if byte.is_ascii_alphabetic() || byte == b'_' {
            let end = bytes[index..]
                .iter()
                .position(|b| !(b.is_ascii_alphanumeric() || *b == b'_'))
                .map_or(bytes.len(), |p| index + p);
            if KEYWORDS.contains(&&line[index..end]) {
                push(index, end, TokenStyle::Keyword);
            }
            index = end;
        } else {
            index += 1;
        }
    }
}

/// Simula um serviço de segundo plano (parser, LSP) que notifica a interface
/// a partir de outra thread. Cada evento leva o instante de envio, para medir
/// a latência de entrega do lado Swift.
pub fn spawn_background_events(event_count: u32, mut deliver: impl FnMut(u32, u64) + Send + 'static) {
    let (ready_sender, ready_receiver) = mpsc::channel();
    thread::spawn(move || {
        ready_sender.send(()).ok();
        for sequence in 0..event_count {
            deliver(sequence, monotonic_nanoseconds());
            // Pausa curta para medir entregas isoladas, não uma rajada enfileirada.
            thread::sleep(std::time::Duration::from_micros(200));
        }
    });
    ready_receiver.recv().ok();
}

/// Relógio monotônico comum ao Rust e ao Swift (`clock_gettime_nsec_np` com
/// `CLOCK_UPTIME_RAW`), para comparar instantes medidos nos dois lados.
pub fn monotonic_nanoseconds() -> u64 {
    unsafe extern "C" {
        fn clock_gettime_nsec_np(clock_id: u32) -> u64;
    }
    const CLOCK_UPTIME_RAW: u32 = 8;
    // SAFETY: função da libc do macOS, sem pré-condições, só lê o relógio.
    unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}

/// Texto de teste determinístico, parecido com código, com Unicode.
pub fn generate_source_text(minimum_bytes: usize) -> String {
    const LINES: &[&str] = &[
        "fn calculate_document_line_count(document: &Document) -> usize {",
        "    let current_document_revision = document.revision();",
        "    for (line_index, line) in document.lines().enumerate() {",
        "        if line.is_empty() { return 0; }",
        "    // Comentário com acentuação: edição, revisão, coração.",
        "    let message = \"Olá, mundo! 你好 🚀👩‍💻\";",
        "    let limit = 4096 + 128 * index;",
        "}",
    ];
    let mut text = String::with_capacity(minimum_bytes + 128);
    let mut index = 0;
    while text.len() < minimum_bytes {
        text.push_str(LINES[index % LINES.len()]);
        text.push('\n');
        index += 7;
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn viewport_lines_and_spans_are_consistent() {
        let document = EditorDocument::new(&generate_source_text(10_000));
        let viewport = document.viewport(3, 20);
        assert_eq!(viewport.line_starts.len(), 20);
        for span in &viewport.spans {
            let end = (span.start_byte + span.length_bytes) as usize;
            assert!(viewport.text.is_char_boundary(span.start_byte as usize));
            assert!(viewport.text.is_char_boundary(end));
        }
        assert!(viewport.spans.iter().any(|span| span.style == TokenStyle::Keyword));
        assert!(viewport.spans.iter().any(|span| span.style == TokenStyle::String));
    }

    #[test]
    fn invalid_edits_are_rejected_without_panicking() {
        let mut document = EditorDocument::new("olá");
        assert_eq!(document.insert(99, "x"), Err(EditError::OffsetOutOfBounds { offset: 99, length: 4 }));
        assert_eq!(document.insert(3, "x"), Err(EditError::NotCharacterBoundary { offset: 3 }));
        assert_eq!(document.delete(2, 1), Err(EditError::InvalidRange { start: 2, end: 1 }));
        assert_eq!(document.insert(4, "!"), Ok(1));
        assert_eq!(document.viewport(0, 10).text, "olá!");
    }

    #[test]
    fn empty_document_has_one_empty_line() {
        let document = EditorDocument::new("");
        let viewport = document.viewport(0, 60);
        assert_eq!(viewport.line_starts, vec![0]);
        assert_eq!(viewport.text, "");
    }
}
