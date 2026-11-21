//! PoC-1 — Núcleo mínimo para a comparação de renderização.
//!
//! Código descartável. Segue os ADRs aprovados: rope com `crop` (0001) e
//! fronteira UniFFI com dados empacotados (0002).
//!
//! A interface do macOS trabalha em UTF-16 (`NSString`, `CTLine`,
//! `NSTextInputClient`, acessibilidade). Por isso esta API recebe e devolve
//! posições em unidades UTF-16; o núcleo converte para bytes internamente.

use std::sync::{Arc, Mutex};

use crop::Rope;

uniffi::setup_scaffolding!();

#[derive(Debug, uniffi::Error)]
pub enum EditFailure {
    /// Fora do documento.
    OutOfBounds { offset: u64, length: u64 },
    /// No meio de um par substituto UTF-16 (por exemplo, dentro de um emoji).
    InsideSurrogatePair { offset: u64 },
    InvalidRange { start: u64, end: u64 },
}

impl std::fmt::Display for EditFailure {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(formatter, "{self:?}")
    }
}

impl std::error::Error for EditFailure {}

/// Viewport empacotado, conforme o ADR 0002.
///
/// `text` contém as linhas concatenadas (com `\n`).
/// `packed`, em little-endian:
/// - para cada linha: `u32` byte inicial em `text`, `u32` tamanho em bytes sem o `\n`;
/// - em seguida, para cada span: `u32` índice da linha no viewport,
///   `u32` início em UTF-16 relativo à linha, `u32` tamanho em UTF-16, `u8` estilo.
#[derive(uniffi::Record)]
pub struct PackedViewport {
    pub revision: u64,
    pub first_line: u64,
    pub line_count: u32,
    pub span_count: u32,
    pub text: String,
    pub packed: Vec<u8>,
}

pub const PACKED_LINE_BYTES: u32 = 8;
pub const PACKED_SPAN_BYTES: u32 = 13;

struct DocumentState {
    rope: Rope,
    revision: u64,
}

impl DocumentState {
    fn line_count(&self) -> usize {
        self.rope.line_of_byte(self.rope.byte_len()) + 1
    }

    fn utf16_length(&self) -> usize {
        self.rope.utf16_len()
    }

    fn utf16_of_line(&self, line: usize) -> usize {
        self.rope.utf16_code_unit_of_byte(self.rope.byte_of_line(line))
    }

    /// Linha que contém o offset UTF-16. Busca binária sobre os inícios de linha
    /// porque a conversão direta do `crop` entra em pânico no meio de um par
    /// substituto, e um pânico nunca pode atravessar a fronteira.
    fn line_of_utf16(&self, utf16_offset: usize) -> usize {
        let (mut low, mut high) = (0, self.line_count() - 1);
        while low < high {
            let middle = (low + high).div_ceil(2);
            if self.utf16_of_line(middle) <= utf16_offset { low = middle } else { high = middle - 1 }
        }
        low
    }

    /// Tamanho da linha em UTF-16, sem o `\n`.
    ///
    /// O `crop` não conta a linha vazia depois de um `\n` final (o editor conta),
    /// e `Rope::line` entra em pânico com ela: por isso a verificação.
    fn line_utf16_length(&self, line: usize) -> usize {
        if line >= self.rope.line_len() {
            return 0;
        }
        self.rope.line(line).chars().map(char::len_utf16).sum()
    }

    fn byte_of_utf16(&self, utf16_offset: usize) -> Result<usize, EditFailure> {
        let length = self.utf16_length();
        if utf16_offset > length {
            return Err(EditFailure::OutOfBounds { offset: utf16_offset as u64, length: length as u64 });
        }
        let line = self.line_of_utf16(utf16_offset);
        let line_start_byte = self.rope.byte_of_line(line);
        let mut remaining = utf16_offset - self.rope.utf16_code_unit_of_byte(line_start_byte);
        let mut byte = line_start_byte;
        if line >= self.rope.line_len() {
            // Linha vazia final: só o próprio início é válido.
            return Ok(byte);
        }
        for character in self.rope.line(line).chars() {
            if remaining == 0 {
                break;
            }
            let units = character.len_utf16();
            if remaining < units {
                return Err(EditFailure::InsideSurrogatePair { offset: utf16_offset as u64 });
            }
            remaining -= units;
            byte += character.len_utf8();
        }
        Ok(byte)
    }
}

#[derive(uniffi::Object)]
pub struct EditorDocument {
    state: Mutex<DocumentState>,
}

#[uniffi::export]
impl EditorDocument {
    #[uniffi::constructor]
    pub fn new(text: String) -> Arc<Self> {
        Arc::new(Self { state: Mutex::new(DocumentState { rope: Rope::from(text), revision: 0 }) })
    }

    pub fn revision(&self) -> u64 {
        self.state.lock().unwrap().revision
    }

    pub fn line_count(&self) -> u64 {
        self.state.lock().unwrap().line_count() as u64
    }

    pub fn utf16_length(&self) -> u64 {
        self.state.lock().unwrap().utf16_length() as u64
    }

    /// Offset UTF-16 (no documento) do início da linha.
    pub fn utf16_offset_of_line(&self, line: u64) -> u64 {
        let state = self.state.lock().unwrap();
        let line = (line as usize).min(state.line_count() - 1);
        state.utf16_of_line(line) as u64
    }

    pub fn line_of_utf16_offset(&self, utf16_offset: u64) -> u64 {
        let state = self.state.lock().unwrap();
        state.line_of_utf16((utf16_offset as usize).min(state.utf16_length())) as u64
    }

    /// Tamanho da linha em UTF-16, sem o `\n`.
    pub fn line_utf16_length(&self, line: u64) -> u64 {
        let state = self.state.lock().unwrap();
        let line = (line as usize).min(state.line_count() - 1);
        state.line_utf16_length(line) as u64
    }

    /// Primitiva única de edição: substitui `[start, end)` (UTF-16) por `text`.
    /// Inserir é `start == end`; apagar é `text` vazio.
    pub fn replace_utf16(&self, start: u64, end: u64, text: String) -> Result<u64, EditFailure> {
        if start > end {
            return Err(EditFailure::InvalidRange { start, end });
        }
        let mut state = self.state.lock().unwrap();
        let start_byte = state.byte_of_utf16(start as usize)?;
        let end_byte = state.byte_of_utf16(end as usize)?;
        state.rope.replace(start_byte..end_byte, text);
        state.revision += 1;
        Ok(state.revision)
    }

    /// Texto de um intervalo UTF-16. Usado pelo método de entrada e pela acessibilidade.
    pub fn text_in_utf16_range(&self, start: u64, end: u64) -> Result<String, EditFailure> {
        if start > end {
            return Err(EditFailure::InvalidRange { start, end });
        }
        let state = self.state.lock().unwrap();
        let start_byte = state.byte_of_utf16(start as usize)?;
        let end_byte = state.byte_of_utf16(end as usize)?;
        Ok(state.rope.byte_slice(start_byte..end_byte).to_string())
    }

    pub fn viewport(&self, first_line: u64, line_count: u64) -> PackedViewport {
        let state = self.state.lock().unwrap();
        let total_lines = state.line_count();
        let first_line = (first_line as usize).min(total_lines - 1);
        let last_line = (first_line + line_count as usize).min(total_lines);
        let start_byte = state.rope.byte_of_line(first_line);
        let end_byte = if last_line >= total_lines { state.rope.byte_len() } else { state.rope.byte_of_line(last_line) };
        let text = state.rope.byte_slice(start_byte..end_byte).to_string();
        let revision = state.revision;
        drop(state);

        let mut line_entries = Vec::with_capacity(last_line - first_line);
        let mut span_entries = Vec::new();
        let mut line_start = 0usize;
        for (line_index, line) in text.split_inclusive('\n').enumerate() {
            let content = line.strip_suffix('\n').unwrap_or(line);
            line_entries.push((line_start as u32, content.len() as u32));
            highlight_line_utf16(content, line_index as u32, &mut span_entries);
            line_start += line.len();
        }
        // Última linha vazia (documento vazio ou terminado em `\n`).
        while line_entries.len() < last_line - first_line {
            line_entries.push((text.len() as u32, 0));
        }

        let mut packed = Vec::with_capacity(
            line_entries.len() * PACKED_LINE_BYTES as usize + span_entries.len() * PACKED_SPAN_BYTES as usize,
        );
        for (start, length) in &line_entries {
            packed.extend_from_slice(&start.to_le_bytes());
            packed.extend_from_slice(&length.to_le_bytes());
        }
        for span in &span_entries {
            packed.extend_from_slice(&span.line.to_le_bytes());
            packed.extend_from_slice(&span.utf16_start.to_le_bytes());
            packed.extend_from_slice(&span.utf16_length.to_le_bytes());
            packed.push(span.style);
        }
        PackedViewport {
            revision,
            first_line: first_line as u64,
            line_count: line_entries.len() as u32,
            span_count: span_entries.len() as u32,
            text,
            packed,
        }
    }
}

struct Span {
    line: u32,
    utf16_start: u32,
    utf16_length: u32,
    style: u8,
}

const KEYWORDS: &[&str] = &["fn", "let", "for", "if", "in", "return", "struct", "impl", "match", "type", "mut"];
pub const STYLE_KEYWORD: u8 = 1;
pub const STYLE_STRING: u8 = 2;
pub const STYLE_COMMENT: u8 = 3;
pub const STYLE_NUMBER: u8 = 4;

/// Tokenizador sintético (o real virá do Tree-sitter, PoC-4), com spans já
/// convertidos para UTF-16 relativo à linha, que é o que o Core Text usa.
fn highlight_line_utf16(line: &str, line_index: u32, spans: &mut Vec<Span>) {
    let bytes = line.as_bytes();
    // Conversão byte → UTF-16 incremental: os spans saem em ordem crescente.
    let mut converted_byte = 0usize;
    let mut converted_utf16 = 0u32;
    let mut to_utf16 = |byte_offset: usize| -> u32 {
        for character in line[converted_byte..byte_offset].chars() {
            converted_utf16 += character.len_utf16() as u32;
        }
        converted_byte = byte_offset;
        converted_utf16
    };
    let mut push = |start: usize, end: usize, style: u8, to_utf16: &mut dyn FnMut(usize) -> u32| {
        let utf16_start = to_utf16(start);
        let utf16_end = to_utf16(end);
        spans.push(Span { line: line_index, utf16_start, utf16_length: utf16_end - utf16_start, style });
    };
    let mut index = 0;
    while index < bytes.len() {
        let byte = bytes[index];
        if byte == b'/' && bytes.get(index + 1) == Some(&b'/') {
            push(index, bytes.len(), STYLE_COMMENT, &mut to_utf16);
            return;
        } else if byte == b'"' {
            let end = bytes[index + 1..].iter().position(|&b| b == b'"').map_or(bytes.len(), |p| index + 2 + p);
            push(index, end, STYLE_STRING, &mut to_utf16);
            index = end;
        } else if byte.is_ascii_digit() {
            let end = bytes[index..].iter().position(|b| !b.is_ascii_digit()).map_or(bytes.len(), |p| index + p);
            push(index, end, STYLE_NUMBER, &mut to_utf16);
            index = end;
        } else if byte.is_ascii_alphabetic() || byte == b'_' {
            let end = bytes[index..]
                .iter()
                .position(|b| !(b.is_ascii_alphanumeric() || *b == b'_'))
                .map_or(bytes.len(), |p| index + p);
            if KEYWORDS.contains(&&line[index..end]) {
                push(index, end, STYLE_KEYWORD, &mut to_utf16);
            }
            index = end;
        } else {
            index += 1;
        }
    }
}

/// Documentos de teste gerados no Rust, para que as duas abordagens recebam
/// exatamente o mesmo texto.
#[derive(uniffi::Enum)]
pub enum TestDocument {
    /// Código com pelo menos `minimum_bytes` bytes.
    SourceCode { minimum_bytes: u64 },
    /// Código curto com uma linha de `characters` caracteres no meio.
    LongLine { characters: u64 },
}

#[uniffi::export]
pub fn generate_test_document(kind: TestDocument) -> String {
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
    let source = |minimum_bytes: usize| {
        let mut text = String::with_capacity(minimum_bytes + 128);
        let mut index = 0;
        while text.len() < minimum_bytes {
            text.push_str(LINES[index % LINES.len()]);
            text.push('\n');
            index += 7;
        }
        text
    };
    match kind {
        TestDocument::SourceCode { minimum_bytes } => source(minimum_bytes as usize),
        TestDocument::LongLine { characters } => {
            let mut text = source(4_000);
            let pattern = "let value_🚀 = \"çãõ 你好\" + 12345; ";
            let pattern_characters = pattern.chars().count();
            text.push_str("    ");
            for _ in 0..(characters as usize / pattern_characters) {
                text.push_str(pattern);
            }
            text.push('\n');
            text.push_str(&source(4_000));
            text
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utf16_round_trip_and_surrogate_rejection() {
        let document = EditorDocument::new("a🚀b\nçd\n".to_owned());
        assert_eq!(document.utf16_length(), 8);
        assert_eq!(document.line_count(), 3);
        assert_eq!(document.utf16_offset_of_line(1), 5);
        assert_eq!(document.line_of_utf16_offset(4), 0);
        assert_eq!(document.line_of_utf16_offset(5), 1);
        assert!(matches!(document.replace_utf16(2, 2, "x".into()), Err(EditFailure::InsideSurrogatePair { .. })));
        assert!(matches!(document.replace_utf16(0, 99, String::new()), Err(EditFailure::OutOfBounds { .. })));
        assert_eq!(document.replace_utf16(1, 3, "Ω".into()).unwrap(), 1);
        assert_eq!(document.text_in_utf16_range(0, 4).unwrap(), "aΩb\n");
        assert_eq!(document.line_utf16_length(1), 2);
    }

    #[test]
    fn viewport_packs_lines_and_spans() {
        let document = EditorDocument::new(generate_test_document(TestDocument::SourceCode { minimum_bytes: 5_000 }));
        let viewport = document.viewport(2, 10);
        assert_eq!(viewport.line_count, 10);
        assert_eq!(
            viewport.packed.len(),
            (10 * PACKED_LINE_BYTES + viewport.span_count * PACKED_SPAN_BYTES) as usize
        );
        assert!(viewport.span_count > 0);
    }

    #[test]
    fn trailing_empty_line_is_part_of_the_viewport() {
        let document = EditorDocument::new("a\n".to_owned());
        let viewport = document.viewport(0, 10);
        assert_eq!(viewport.line_count, 2);
    }

    #[test]
    fn final_empty_line_is_addressable() {
        let document = EditorDocument::new("ab\n".to_owned());
        assert_eq!(document.line_utf16_length(1), 0);
        assert_eq!(document.line_of_utf16_offset(3), 1);
        assert_eq!(document.replace_utf16(3, 3, "c".into()).unwrap(), 1);
        assert_eq!(document.text_in_utf16_range(0, 4).unwrap(), "ab\nc");
        assert_eq!(document.line_utf16_length(1), 1);
    }
}
