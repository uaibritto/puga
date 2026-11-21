//! Gap buffer — linha de base simples, implementada só para a PoC.
//!
//! Layout físico: `[texto antes do gap][gap vazio][texto depois do gap]`.
//! Inserir no cursor é O(1) amortizado; mover o gap custa O(distância).
//!
//! Índice de linhas: as posições dos `\n` são guardadas em coordenadas
//! *físicas*. Assim, digitar no gap não altera nenhuma posição, e mover o gap
//! só altera as quebras que atravessam o gap. Esse é o truque clássico para
//! que um gap buffer tenha consulta de linha em O(log n).
//!
//! Limitação deliberada: não há índice UTF-16. A conversão byte ↔ UTF-16
//! percorre o texto, O(n). Adicionar esse índice exigiria uma árvore de
//! somas parciais — e aí o gap buffer passa a ter a complexidade de uma rope.

use std::ops::Range;
use std::sync::Arc;

use crate::TextBuffer;

const MINIMUM_GAP_BYTES: usize = 4096;

pub struct GapBuffer {
    storage: Vec<u8>,
    gap_start: usize,
    gap_end: usize,
    /// Posições físicas de cada `\n`, em ordem crescente.
    physical_line_break_positions: Vec<usize>,
}

impl GapBuffer {
    fn gap_length(&self) -> usize {
        self.gap_end - self.gap_start
    }

    fn physical_to_logical(&self, physical: usize) -> usize {
        if physical < self.gap_start { physical } else { physical - self.gap_length() }
    }

    fn logical_to_physical(&self, logical: usize) -> usize {
        if logical < self.gap_start { logical } else { logical + self.gap_length() }
    }

    fn move_gap_to(&mut self, logical_offset: usize) {
        let gap_length = self.gap_length();
        if logical_offset < self.gap_start {
            // Bytes [logical_offset, gap_start) passam para depois do gap.
            let moved = self.gap_start - logical_offset;
            self.storage.copy_within(logical_offset..self.gap_start, self.gap_end - moved);
            let first = self.physical_line_break_positions.partition_point(|&p| p < logical_offset);
            let last = self.physical_line_break_positions.partition_point(|&p| p < self.gap_start);
            for position in &mut self.physical_line_break_positions[first..last] {
                *position += gap_length;
            }
            self.gap_start = logical_offset;
            self.gap_end -= moved;
        } else if logical_offset > self.gap_start {
            // Bytes [gap_end, gap_end + moved) passam para antes do gap.
            let moved = logical_offset - self.gap_start;
            self.storage.copy_within(self.gap_end..self.gap_end + moved, self.gap_start);
            let first = self.physical_line_break_positions.partition_point(|&p| p < self.gap_end);
            let last = self
                .physical_line_break_positions
                .partition_point(|&p| p < self.gap_end + moved);
            for position in &mut self.physical_line_break_positions[first..last] {
                *position -= gap_length;
            }
            self.gap_start += moved;
            self.gap_end += moved;
        }
    }

    fn ensure_gap_capacity(&mut self, required: usize) {
        if self.gap_length() >= required {
            return;
        }
        // Crescimento geométrico para manter a inserção O(1) amortizada.
        let growth = required.max(MINIMUM_GAP_BYTES).max(self.storage.len() / 8);
        let old_gap_end = self.gap_end;
        let old_length = self.storage.len();
        self.storage.resize(old_length + growth, 0);
        self.storage.copy_within(old_gap_end..old_length, old_gap_end + growth);
        let first = self.physical_line_break_positions.partition_point(|&p| p < old_gap_end);
        for position in &mut self.physical_line_break_positions[first..] {
            *position += growth;
        }
        self.gap_end += growth;
    }

    fn logical_bytes(&self, range: Range<usize>) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(range.len());
        if range.start < self.gap_start {
            bytes.extend_from_slice(&self.storage[range.start..range.end.min(self.gap_start)]);
        }
        if range.end > self.gap_start {
            let start = self.logical_to_physical(range.start.max(self.gap_start));
            let end = self.logical_to_physical(range.end);
            bytes.extend_from_slice(&self.storage[start..end]);
        }
        bytes
    }

    fn utf16_length_of_logical_range(&self, range: Range<usize>) -> usize {
        let before = &self.storage[range.start.min(self.gap_start)..range.end.min(self.gap_start)];
        let after_start = self.logical_to_physical(range.start.max(self.gap_start));
        let after_end = self.logical_to_physical(range.end.max(self.gap_start));
        let after = &self.storage[after_start..after_end];
        utf16_units_in_bytes(before) + utf16_units_in_bytes(after)
    }
}

/// Unidades UTF-16 em uma sequência de bytes UTF-8, contadas byte a byte:
/// bytes de continuação valem 0, inícios de sequência de 4 bytes valem 2
/// (par substituto em UTF-16), os demais valem 1.
pub(crate) fn utf16_units_in_bytes(bytes: &[u8]) -> usize {
    bytes
        .iter()
        .map(|&byte| {
            if byte & 0xC0 == 0x80 {
                0
            } else if byte >= 0xF0 {
                2
            } else {
                1
            }
        })
        .sum()
}

impl TextBuffer for GapBuffer {
    /// O snapshot de um gap buffer é uma cópia do texto inteiro: O(n).
    type Snapshot = Arc<str>;

    fn from_text(text: &str) -> Self {
        let mut storage = Vec::with_capacity(text.len() + MINIMUM_GAP_BYTES);
        storage.extend_from_slice(text.as_bytes());
        let gap_start = storage.len();
        storage.resize(gap_start + MINIMUM_GAP_BYTES, 0);
        let physical_line_break_positions =
            text.bytes().enumerate().filter(|&(_, byte)| byte == b'\n').map(|(i, _)| i).collect();
        Self { gap_start, gap_end: storage.len(), storage, physical_line_break_positions }
    }

    fn insert(&mut self, byte_offset: usize, text: &str) {
        self.move_gap_to(byte_offset);
        self.ensure_gap_capacity(text.len());
        let insert_at = self.gap_start;
        self.storage[insert_at..insert_at + text.len()].copy_from_slice(text.as_bytes());
        let new_breaks: Vec<usize> = text
            .bytes()
            .enumerate()
            .filter(|&(_, byte)| byte == b'\n')
            .map(|(i, _)| insert_at + i)
            .collect();
        if !new_breaks.is_empty() {
            let index = self.physical_line_break_positions.partition_point(|&p| p < insert_at);
            self.physical_line_break_positions.splice(index..index, new_breaks);
        }
        self.gap_start += text.len();
    }

    fn delete(&mut self, byte_range: Range<usize>) {
        // Posiciona o gap no fim do intervalo e o "estende" para trás.
        self.move_gap_to(byte_range.end);
        let first = self.physical_line_break_positions.partition_point(|&p| p < byte_range.start);
        let last = self.physical_line_break_positions.partition_point(|&p| p < byte_range.end);
        self.physical_line_break_positions.drain(first..last);
        self.gap_start = byte_range.start;
    }

    fn byte_length(&self) -> usize {
        self.storage.len() - self.gap_length()
    }

    fn line_count(&self) -> usize {
        self.physical_line_break_positions.len() + 1
    }

    fn byte_offset_of_line(&self, line_index: usize) -> usize {
        if line_index == 0 {
            return 0;
        }
        self.physical_to_logical(self.physical_line_break_positions[line_index - 1]) + 1
    }

    fn line_of_byte_offset(&self, byte_offset: usize) -> usize {
        let physical = self.logical_to_physical(byte_offset);
        // Quebras estritamente antes do byte. Um `\n` pertence à linha que ele termina.
        self.physical_line_break_positions.partition_point(|&p| p < physical)
    }

    fn utf16_offset_of_byte_offset(&self, byte_offset: usize) -> usize {
        self.utf16_length_of_logical_range(0..byte_offset)
    }

    fn byte_offset_of_utf16_offset(&self, utf16_offset: usize) -> usize {
        let mut remaining = utf16_offset;
        let mut logical = 0;
        let length = self.byte_length();
        while remaining > 0 && logical < length {
            let byte = self.storage[self.logical_to_physical(logical)];
            let units = utf16_units_in_bytes(&[byte]);
            remaining -= units.min(remaining);
            logical += 1;
            // Pula bytes de continuação do caractere atual.
            while logical < length && self.storage[self.logical_to_physical(logical)] & 0xC0 == 0x80 {
                logical += 1;
            }
        }
        logical
    }

    fn text_of_lines(&self, first_line: usize, line_count: usize) -> String {
        let last_line = (first_line + line_count).min(self.line_count());
        let start = self.byte_offset_of_line(first_line);
        let end = if last_line == self.line_count() {
            self.byte_length()
        } else {
            self.byte_offset_of_line(last_line)
        };
        String::from_utf8(self.logical_bytes(start..end)).expect("buffer sempre contém UTF-8 válido")
    }

    fn to_text(&self) -> String {
        String::from_utf8(self.logical_bytes(0..self.byte_length()))
            .expect("buffer sempre contém UTF-8 válido")
    }

    fn snapshot(&self) -> Self::Snapshot {
        Arc::from(self.to_text())
    }
}
