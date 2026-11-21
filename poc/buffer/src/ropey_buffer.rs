//! Rope com o crate `ropey` (MIT).
//!
//! O `ropey` indexa internamente por caractere (code point), não por byte.
//! Cada operação em bytes paga uma conversão byte ↔ caractere, que é O(log n).
//! Isso é parte do que a PoC mede.

use std::ops::Range;

use ropey::Rope;

use crate::TextBuffer;

pub struct RopeyBuffer {
    rope: Rope,
}

impl TextBuffer for RopeyBuffer {
    /// `Rope::clone` compartilha os nós por contagem de referência: O(1).
    type Snapshot = Rope;

    fn from_text(text: &str) -> Self {
        Self { rope: Rope::from_str(text) }
    }

    fn insert(&mut self, byte_offset: usize, text: &str) {
        let char_index = self.rope.byte_to_char(byte_offset);
        self.rope.insert(char_index, text);
    }

    fn delete(&mut self, byte_range: Range<usize>) {
        let start_char = self.rope.byte_to_char(byte_range.start);
        let end_char = self.rope.byte_to_char(byte_range.end);
        self.rope.remove(start_char..end_char);
    }

    fn byte_length(&self) -> usize {
        self.rope.len_bytes()
    }

    fn line_count(&self) -> usize {
        // Sem a feature `cr_lines`/`unicode_lines`, o ropey conta só `\n`,
        // e já usa a convenção "quebras + 1".
        self.rope.len_lines()
    }

    fn byte_offset_of_line(&self, line_index: usize) -> usize {
        self.rope.line_to_byte(line_index)
    }

    fn line_of_byte_offset(&self, byte_offset: usize) -> usize {
        self.rope.byte_to_line(byte_offset)
    }

    fn utf16_offset_of_byte_offset(&self, byte_offset: usize) -> usize {
        let char_index = self.rope.byte_to_char(byte_offset);
        self.rope.char_to_utf16_cu(char_index)
    }

    fn byte_offset_of_utf16_offset(&self, utf16_offset: usize) -> usize {
        let char_index = self.rope.utf16_cu_to_char(utf16_offset);
        self.rope.char_to_byte(char_index)
    }

    fn text_of_lines(&self, first_line: usize, line_count: usize) -> String {
        let total_lines = self.rope.len_lines();
        let last_line = (first_line + line_count).min(total_lines);
        let start_char = self.rope.line_to_char(first_line);
        let end_char = self.rope.line_to_char(last_line);
        self.rope.slice(start_char..end_char).to_string()
    }

    fn to_text(&self) -> String {
        self.rope.to_string()
    }

    fn snapshot(&self) -> Self::Snapshot {
        self.rope.clone()
    }
}
