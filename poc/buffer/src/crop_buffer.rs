//! Rope com o crate `crop` (MIT).
//!
//! Diferente do `ropey`, o `crop` indexa diretamente por byte, a mesma unidade
//! do Tree-sitter. A métrica UTF-16 vem da feature `utf16-metric`.

use std::ops::Range;

use crop::Rope;

use crate::TextBuffer;

pub struct CropBuffer {
    rope: Rope,
}

impl TextBuffer for CropBuffer {
    /// `Rope::clone` compartilha os nós por `Arc`: O(1).
    type Snapshot = Rope;

    fn from_text(text: &str) -> Self {
        Self { rope: Rope::from(text) }
    }

    fn insert(&mut self, byte_offset: usize, text: &str) {
        self.rope.insert(byte_offset, text);
    }

    fn delete(&mut self, byte_range: Range<usize>) {
        self.rope.delete(byte_range);
    }

    fn byte_length(&self) -> usize {
        self.rope.byte_len()
    }

    fn line_count(&self) -> usize {
        // `crop::Rope::line_len` não conta a linha vazia depois de um `\n` final.
        // A convenção do editor conta: por isso "linha do último byte + 1".
        self.rope.line_of_byte(self.rope.byte_len()) + 1
    }

    fn byte_offset_of_line(&self, line_index: usize) -> usize {
        self.rope.byte_of_line(line_index)
    }

    fn line_of_byte_offset(&self, byte_offset: usize) -> usize {
        self.rope.line_of_byte(byte_offset)
    }

    fn utf16_offset_of_byte_offset(&self, byte_offset: usize) -> usize {
        self.rope.utf16_code_unit_of_byte(byte_offset)
    }

    fn byte_offset_of_utf16_offset(&self, utf16_offset: usize) -> usize {
        self.rope.byte_of_utf16_code_unit(utf16_offset)
    }

    fn text_of_lines(&self, first_line: usize, line_count: usize) -> String {
        let last_line = (first_line + line_count).min(self.line_count());
        let start_byte = self.byte_offset_of_line(first_line);
        let end_byte = if last_line == self.line_count() {
            self.rope.byte_len()
        } else {
            self.byte_offset_of_line(last_line)
        };
        self.rope.byte_slice(start_byte..end_byte).to_string()
    }

    fn to_text(&self) -> String {
        self.rope.to_string()
    }

    fn snapshot(&self) -> Self::Snapshot {
        self.rope.clone()
    }
}
