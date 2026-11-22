//! Documento sobre a rope `crop` e leitura de snapshots pelo Tree-sitter.
//!
//! Este é o único módulo que conhece o `crop` além dos testes (ADR 0001, item 3,
//! reproduzido em miniatura). O resto da PoC enxerga `Document`, `Snapshot`,
//! `SnapshotReader` e `SnapshotText`.

use std::ops::Range;

use crop::Rope;
use crop::iter::Chunks;
use tree_sitter::{InputEdit, Node, Point, TextProvider};

/// Número de revisão do documento. Cresce a cada edição (ADR 0002: resultados
/// de segundo plano são versionados por revisão).
pub type Revision = u64;

/// Documento editável na thread principal.
pub struct Document {
    rope: Rope,
    revision: Revision,
}

/// Cópia imutável do documento numa revisão. Criar é O(1) (clone da rope,
/// estrutura compartilhada); é o único meio de outra thread ler o texto.
#[derive(Clone)]
pub struct Snapshot {
    rope: Rope,
    revision: Revision,
}

impl Document {
    pub fn new(text: &str) -> Self {
        Self { rope: Rope::from(text), revision: 0 }
    }

    pub fn revision(&self) -> Revision {
        self.revision
    }

    pub fn byte_len(&self) -> usize {
        self.rope.byte_len()
    }

    pub fn snapshot(&self) -> Snapshot {
        Snapshot { rope: self.rope.clone(), revision: self.revision }
    }

    /// Substitui `range` (bytes, em fronteiras de caractere) por `text` e devolve a
    /// descrição da edição no formato do Tree-sitter. Custo: O(log n).
    pub fn replace(&mut self, range: Range<usize>, text: &str) -> InputEdit {
        let start_position = point_of_byte(&self.rope, range.start);
        let old_end_position = point_of_byte(&self.rope, range.end);
        if range.is_empty() {
            if !text.is_empty() {
                self.rope.insert(range.start, text);
            }
        } else if text.is_empty() {
            self.rope.delete(range.clone());
        } else {
            self.rope.replace(range.clone(), text);
        }
        let new_end_byte = range.start + text.len();
        let new_end_position = point_of_byte(&self.rope, new_end_byte);
        self.revision += 1;
        InputEdit {
            start_byte: range.start,
            old_end_byte: range.end,
            new_end_byte,
            start_position,
            old_end_position,
            new_end_position,
        }
    }

    pub fn is_char_boundary(&self, byte: usize) -> bool {
        self.rope.is_char_boundary(byte)
    }

    /// Byte inicial da linha `line` (para montar viewports nos testes e no harness).
    pub fn byte_of_line(&self, line: usize) -> usize {
        self.rope.byte_of_line(line.min(self.rope.line_len()))
    }

    pub fn line_len(&self) -> usize {
        self.rope.line_len()
    }

    pub fn text(&self) -> String {
        self.rope.to_string()
    }
}

fn point_of_byte(rope: &Rope, byte: usize) -> Point {
    let row = rope.line_of_byte(byte);
    Point { row, column: byte - rope.byte_of_line(row) }
}

impl Snapshot {
    pub fn revision(&self) -> Revision {
        self.revision
    }

    pub fn byte_len(&self) -> usize {
        self.rope.byte_len()
    }

    pub fn reader(&self) -> SnapshotReader<'_> {
        SnapshotReader { rope: &self.rope, chunk_start: 0, chunk: "", rest: None }
    }

    pub fn text_provider(&self) -> SnapshotText<'_> {
        SnapshotText { rope: &self.rope }
    }

    /// Intervalo ajustado para fronteiras de caractere (início para trás, fim
    /// para a frente), dentro do documento.
    pub fn char_safe_range(&self, range: Range<usize>) -> Range<usize> {
        char_safe_range(&self.rope, range)
    }

    /// Texto de um intervalo, ajustado para fronteiras de caractere.
    pub fn slice_to_string(&self, range: Range<usize>) -> String {
        let range = char_safe_range(&self.rope, range);
        self.rope.byte_slice(range).to_string()
    }

    pub fn text(&self) -> String {
        self.rope.to_string()
    }

    pub fn byte_of_line(&self, line: usize) -> usize {
        self.rope.byte_of_line(line.min(self.rope.line_len()))
    }

    pub fn line_len(&self) -> usize {
        self.rope.line_len()
    }

    /// Linha que contém `byte`.
    pub fn line_of_byte(&self, byte: usize) -> usize {
        self.rope.line_of_byte(byte.min(self.rope.byte_len()))
    }

    /// Início da linha que contém `byte`.
    pub fn line_start_of_byte(&self, byte: usize) -> usize {
        self.rope.byte_of_line(self.line_of_byte(byte))
    }

    /// Intervalo de bytes da linha `line`, sem o terminador.
    pub fn line_range(&self, line: usize) -> Range<usize> {
        let start = self.byte_of_line(line);
        start..start + self.rope.line(line).byte_len()
    }

    /// Copia o texto da linha `line` (sem o terminador) para `out`, reaproveitando
    /// a capacidade do buffer: depois do primeiro quadro, sem alocação.
    pub fn line_text_into(&self, line: usize, out: &mut String) {
        out.clear();
        for chunk in self.rope.line(line).chunks() {
            out.push_str(chunk);
        }
    }
}

fn floor_char_boundary(rope: &Rope, mut byte: usize) -> usize {
    byte = byte.min(rope.byte_len());
    while !rope.is_char_boundary(byte) {
        byte -= 1;
    }
    byte
}

fn ceil_char_boundary(rope: &Rope, mut byte: usize) -> usize {
    byte = byte.min(rope.byte_len());
    while !rope.is_char_boundary(byte) {
        byte += 1;
    }
    byte
}

fn char_safe_range(rope: &Rope, range: Range<usize>) -> Range<usize> {
    let start = floor_char_boundary(rope, range.start);
    let end = ceil_char_boundary(rope, range.end.max(start));
    start..end
}

/// Entrada do `Parser::parse_with_options`: entrega ao Tree-sitter os pedaços da
/// rope **sem copiar o documento**. Leituras sequenciais (o caso comum) avançam o
/// iterador de pedaços em O(1); um salto procura o pedaço em O(log n).
pub struct SnapshotReader<'a> {
    rope: &'a Rope,
    chunk_start: usize,
    chunk: &'a str,
    rest: Option<Chunks<'a>>,
}

impl<'a> SnapshotReader<'a> {
    pub fn read(&mut self, offset: usize) -> &'a [u8] {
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
                // Leitura sequencial (ou salto curto): avança no mesmo iterador.
                match rest.next() {
                    Some(next) => {
                        self.chunk_start = chunk_end;
                        self.chunk = next;
                        continue;
                    }
                    None => return &[],
                }
            }
            self.seek(offset);
        }
    }

    fn seek(&mut self, offset: usize) {
        // O Tree-sitter pode pedir um deslocamento no meio de um caractere
        // multibyte; o `crop` só fatia em fronteiras, então recuamos até a
        // fronteira anterior e devolvemos o pedaço a partir do byte pedido.
        let boundary = floor_char_boundary(self.rope, offset);
        let mut chunks = self.rope.byte_slice(boundary..).chunks();
        self.chunk = chunks.next().unwrap_or("");
        self.chunk_start = boundary;
        self.rest = Some(chunks);
    }
}

/// Fornece ao `QueryCursor` o texto de cada nó (para predicados como `#match?`),
/// também em pedaços e sem cópia.
pub struct SnapshotText<'a> {
    rope: &'a Rope,
}

type ChunkBytes<'a> = std::iter::Map<Chunks<'a>, fn(&'a str) -> &'a [u8]>;

impl<'a> TextProvider<&'a [u8]> for SnapshotText<'a> {
    type I = ChunkBytes<'a>;

    fn text(&mut self, node: Node) -> Self::I {
        let range = char_safe_range(self.rope, node.byte_range());
        self.rope.byte_slice(range).chunks().map(str::as_bytes as fn(&'a str) -> &'a [u8])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reader_returns_every_byte_in_order_and_after_jumps() {
        let text: String = (0..5000).map(|i| format!("linha {i} — ação 漢字 🦀\n")).collect();
        let document = Document::new(&text);
        let snapshot = document.snapshot();
        let mut reader = snapshot.reader();
        let mut rebuilt = Vec::new();
        let mut offset = 0;
        while offset < text.len() {
            let chunk = reader.read(offset);
            assert!(!chunk.is_empty());
            rebuilt.extend_from_slice(chunk);
            offset += chunk.len();
        }
        assert_eq!(rebuilt, text.as_bytes());
        // Saltos, inclusive para o meio de caracteres multibyte.
        for offset in [text.len() - 1, 3, 70_000, 12, text.len() / 2 + 1] {
            let chunk = reader.read(offset);
            assert_eq!(chunk[0], text.as_bytes()[offset]);
            let n = chunk.len().min(text.len() - offset);
            assert_eq!(chunk, &text.as_bytes()[offset..offset + n]);
        }
        assert!(reader.read(text.len()).is_empty());
    }

    #[test]
    fn input_edit_positions_match_text() {
        let mut document = Document::new("ab\ncdé\nfg");
        let edit = document.replace(4..7, "XY\nZ");
        assert_eq!(edit.start_position, Point { row: 1, column: 1 });
        assert_eq!(edit.old_end_position, Point { row: 1, column: 4 });
        assert_eq!(edit.new_end_position, Point { row: 2, column: 1 });
        assert_eq!(document.text(), "ab\ncXY\nZ\nfg");
        assert_eq!(document.revision(), 1);
    }
}
