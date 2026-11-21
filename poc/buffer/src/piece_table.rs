//! Piece table — linha de base implementada só para a PoC.
//!
//! O documento é uma sequência de "peças" que apontam para dois buffers
//! somente-de-acréscimo: o texto original do arquivo e o texto adicionado.
//! Editar nunca altera texto existente; só divide, cria ou remove peças.
//!
//! Como no piece tree do VS Code, cada buffer de origem guarda as posições dos
//! seus `\n`, e pontos de verificação de UTF-16 a cada `CHECKPOINT_INTERVAL`
//! bytes. Assim os metadados de uma peça são calculados sem percorrer o texto.
//!
//! Limitação deliberada: as peças ficam em um `Vec`, não em uma árvore
//! balanceada. Localizar uma posição é O(quantidade de peças). Um piece tree
//! de produção usaria uma árvore e teria O(log n). A PoC mede como o custo
//! cresce com o número de peças, que é o principal ponto fraco da estrutura.

use std::ops::Range;
use std::sync::Arc;

use crate::TextBuffer;
use crate::gap_buffer::utf16_units_in_bytes;

const CHECKPOINT_INTERVAL: usize = 4096;

#[derive(Clone)]
struct SourceBuffer {
    text: String,
    /// Posição de cada `\n` em `text`, em ordem crescente.
    line_break_positions: Vec<usize>,
    /// `utf16_checkpoints[k]` = unidades UTF-16 em `text[..k * CHECKPOINT_INTERVAL]`.
    utf16_checkpoints: Vec<usize>,
}

impl SourceBuffer {
    fn new(text: String) -> Self {
        let mut buffer = Self { text: String::new(), line_break_positions: Vec::new(), utf16_checkpoints: vec![0] };
        buffer.append(&text);
        buffer
    }

    fn append(&mut self, appended: &str) {
        let base = self.text.len();
        self.text.push_str(appended);
        self.line_break_positions.extend(
            appended.bytes().enumerate().filter(|&(_, byte)| byte == b'\n').map(|(i, _)| base + i),
        );
        // Completa os pontos de verificação que passaram a existir.
        let bytes = self.text.as_bytes();
        while (self.utf16_checkpoints.len()) * CHECKPOINT_INTERVAL <= bytes.len() {
            let index = self.utf16_checkpoints.len();
            let previous = self.utf16_checkpoints[index - 1];
            let chunk = &bytes[(index - 1) * CHECKPOINT_INTERVAL..index * CHECKPOINT_INTERVAL];
            self.utf16_checkpoints.push(previous + utf16_units_in_bytes(chunk));
        }
    }

    fn line_breaks_in(&self, range: Range<usize>) -> usize {
        self.line_break_positions.partition_point(|&p| p < range.end)
            - self.line_break_positions.partition_point(|&p| p < range.start)
    }

    /// Unidades UTF-16 em `text[..byte_offset]`.
    fn utf16_prefix(&self, byte_offset: usize) -> usize {
        let checkpoint = byte_offset / CHECKPOINT_INTERVAL;
        let checkpoint_start = checkpoint * CHECKPOINT_INTERVAL;
        self.utf16_checkpoints[checkpoint]
            + utf16_units_in_bytes(&self.text.as_bytes()[checkpoint_start..byte_offset])
    }

    fn utf16_units_in(&self, range: Range<usize>) -> usize {
        self.utf16_prefix(range.end) - self.utf16_prefix(range.start)
    }

    /// Menor offset `b` em `range` tal que `utf16_units_in(range.start..b) == utf16_target`.
    fn byte_offset_for_utf16(&self, range: Range<usize>, utf16_target: usize) -> usize {
        let absolute_target = self.utf16_prefix(range.start) + utf16_target;
        let checkpoint = self.utf16_checkpoints.partition_point(|&units| units <= absolute_target) - 1;
        let mut byte_offset = (checkpoint * CHECKPOINT_INTERVAL).max(range.start);
        let mut units = self.utf16_prefix(byte_offset);
        let bytes = self.text.as_bytes();
        while units < absolute_target && byte_offset < range.end {
            units += utf16_units_in_bytes(&bytes[byte_offset..byte_offset + 1]);
            byte_offset += 1;
        }
        while byte_offset < range.end && bytes[byte_offset] & 0xC0 == 0x80 {
            byte_offset += 1;
        }
        byte_offset
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Source {
    Original,
    Added,
}

#[derive(Clone)]
struct Piece {
    source: Source,
    start: usize,
    byte_length: usize,
    line_break_count: usize,
    utf16_length: usize,
}

pub struct PieceTable {
    original: Arc<SourceBuffer>,
    /// Compartilhado com snapshots. Ao acrescentar texto enquanto um snapshot
    /// ainda o referencia, `Arc::make_mut` copia o buffer inteiro (copy-on-write).
    added: Arc<SourceBuffer>,
    pieces: Vec<Piece>,
}

pub struct PieceTableSnapshot {
    original: Arc<SourceBuffer>,
    added: Arc<SourceBuffer>,
    pieces: Vec<Piece>,
}

impl PieceTableSnapshot {
    pub fn to_text(&self) -> String {
        let mut text = String::new();
        for piece in &self.pieces {
            let source = if piece.source == Source::Original { &self.original } else { &self.added };
            text.push_str(&source.text[piece.start..piece.start + piece.byte_length]);
        }
        text
    }
}

impl PieceTable {
    fn source(&self, source: Source) -> &SourceBuffer {
        match source {
            Source::Original => &self.original,
            Source::Added => &self.added,
        }
    }

    fn make_piece(&self, source: Source, range: Range<usize>) -> Piece {
        let buffer = self.source(source);
        Piece {
            source,
            start: range.start,
            byte_length: range.len(),
            line_break_count: buffer.line_breaks_in(range.clone()),
            utf16_length: buffer.utf16_units_in(range),
        }
    }

    fn piece_text(&self, piece: &Piece) -> &str {
        &self.source(piece.source).text[piece.start..piece.start + piece.byte_length]
    }

    /// Garante que exista uma fronteira de peça em `byte_offset` e devolve o
    /// índice da primeira peça que começa nesse offset (ou `pieces.len()`).
    fn split_at(&mut self, byte_offset: usize) -> usize {
        let mut piece_start = 0;
        for index in 0..self.pieces.len() {
            let piece = &self.pieces[index];
            if byte_offset == piece_start {
                return index;
            }
            let piece_end = piece_start + piece.byte_length;
            if byte_offset < piece_end {
                let inner = byte_offset - piece_start;
                let (source, start, end) = (piece.source, piece.start, piece.start + piece.byte_length);
                let left = self.make_piece(source, start..start + inner);
                let right = self.make_piece(source, start + inner..end);
                self.pieces.splice(index..index + 1, [left, right]);
                return index + 1;
            }
            piece_start = piece_end;
        }
        self.pieces.len()
    }

    /// Peça que contém o byte e offset do início dela.
    fn locate_byte(&self, byte_offset: usize) -> (usize, usize) {
        let mut piece_start = 0;
        for (index, piece) in self.pieces.iter().enumerate() {
            if byte_offset < piece_start + piece.byte_length {
                return (index, piece_start);
            }
            piece_start += piece.byte_length;
        }
        (self.pieces.len(), piece_start)
    }
}

impl TextBuffer for PieceTable {
    /// Cópia da lista de peças (O(peças)) mais duas referências compartilhadas.
    type Snapshot = PieceTableSnapshot;

    fn from_text(text: &str) -> Self {
        let original = Arc::new(SourceBuffer::new(text.to_owned()));
        let added = Arc::new(SourceBuffer::new(String::new()));
        let mut table = Self { original, added, pieces: Vec::new() };
        if !text.is_empty() {
            let piece = table.make_piece(Source::Original, 0..text.len());
            table.pieces.push(piece);
        }
        table
    }

    fn insert(&mut self, byte_offset: usize, text: &str) {
        if text.is_empty() {
            return;
        }
        let added_start = self.added.text.len();
        Arc::make_mut(&mut self.added).append(text);
        let added_end = self.added.text.len();

        // Otimização de digitação: se a peça anterior termina exatamente no fim
        // do buffer adicionado, basta estendê-la em vez de criar uma nova.
        let (index, piece_start) = self.locate_byte(byte_offset.saturating_sub(1));
        if byte_offset > 0 && index < self.pieces.len() {
            let piece = &self.pieces[index];
            let ends_at_offset = piece_start + piece.byte_length == byte_offset;
            if ends_at_offset && piece.source == Source::Added && piece.start + piece.byte_length == added_start {
                let start = piece.start;
                self.pieces[index] = self.make_piece(Source::Added, start..added_end);
                return;
            }
        }

        let insert_index = self.split_at(byte_offset);
        let new_piece = self.make_piece(Source::Added, added_start..added_end);
        self.pieces.insert(insert_index, new_piece);
    }

    fn delete(&mut self, byte_range: Range<usize>) {
        if byte_range.is_empty() {
            return;
        }
        let first = self.split_at(byte_range.start);
        let last = self.split_at(byte_range.end);
        self.pieces.drain(first..last);
    }

    fn byte_length(&self) -> usize {
        self.pieces.iter().map(|piece| piece.byte_length).sum()
    }

    fn line_count(&self) -> usize {
        self.pieces.iter().map(|piece| piece.line_break_count).sum::<usize>() + 1
    }

    fn byte_offset_of_line(&self, line_index: usize) -> usize {
        if line_index == 0 {
            return 0;
        }
        // Procura a peça que contém a (line_index)-ésima quebra de linha.
        let mut breaks_before = 0;
        let mut piece_start = 0;
        for piece in &self.pieces {
            if breaks_before + piece.line_break_count >= line_index {
                let source = self.source(piece.source);
                let first_break = source.line_break_positions.partition_point(|&p| p < piece.start);
                let break_position = source.line_break_positions[first_break + (line_index - breaks_before - 1)];
                return piece_start + (break_position - piece.start) + 1;
            }
            breaks_before += piece.line_break_count;
            piece_start += piece.byte_length;
        }
        panic!("linha {line_index} fora do documento");
    }

    fn line_of_byte_offset(&self, byte_offset: usize) -> usize {
        let mut breaks_before = 0;
        let mut piece_start = 0;
        for piece in &self.pieces {
            if byte_offset < piece_start + piece.byte_length {
                let source = self.source(piece.source);
                let inner_end = piece.start + (byte_offset - piece_start);
                return breaks_before + source.line_breaks_in(piece.start..inner_end);
            }
            breaks_before += piece.line_break_count;
            piece_start += piece.byte_length;
        }
        breaks_before
    }

    fn utf16_offset_of_byte_offset(&self, byte_offset: usize) -> usize {
        let mut units_before = 0;
        let mut piece_start = 0;
        for piece in &self.pieces {
            if byte_offset < piece_start + piece.byte_length {
                let source = self.source(piece.source);
                let inner_end = piece.start + (byte_offset - piece_start);
                return units_before + source.utf16_units_in(piece.start..inner_end);
            }
            units_before += piece.utf16_length;
            piece_start += piece.byte_length;
        }
        units_before
    }

    fn byte_offset_of_utf16_offset(&self, utf16_offset: usize) -> usize {
        let mut units_before = 0;
        let mut piece_start = 0;
        for piece in &self.pieces {
            if utf16_offset < units_before + piece.utf16_length {
                let source = self.source(piece.source);
                let inner = source.byte_offset_for_utf16(
                    piece.start..piece.start + piece.byte_length,
                    utf16_offset - units_before,
                );
                return piece_start + (inner - piece.start);
            }
            units_before += piece.utf16_length;
            piece_start += piece.byte_length;
        }
        piece_start
    }

    fn text_of_lines(&self, first_line: usize, line_count: usize) -> String {
        let total_lines = self.line_count();
        let last_line = (first_line + line_count).min(total_lines);
        let start = self.byte_offset_of_line(first_line);
        let end = if last_line == total_lines { self.byte_length() } else { self.byte_offset_of_line(last_line) };
        let (mut index, mut piece_start) = self.locate_byte(start);
        let mut text = String::with_capacity(end - start);
        while index < self.pieces.len() && piece_start < end {
            let piece = &self.pieces[index];
            let piece_text = self.piece_text(piece);
            let from = start.saturating_sub(piece_start).min(piece.byte_length);
            let to = (end - piece_start).min(piece.byte_length);
            text.push_str(&piece_text[from..to]);
            piece_start += piece.byte_length;
            index += 1;
        }
        text
    }

    fn to_text(&self) -> String {
        self.pieces.iter().map(|piece| self.piece_text(piece)).collect()
    }

    fn snapshot(&self) -> Self::Snapshot {
        PieceTableSnapshot {
            original: Arc::clone(&self.original),
            added: Arc::clone(&self.added),
            pieces: self.pieces.clone(),
        }
    }
}
