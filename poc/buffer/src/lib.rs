//! PoC-3 — Comparação de estruturas de armazenamento de texto.
//!
//! Código descartável. Não é a API do núcleo do Orka.
//!
//! Todas as implementações expõem a mesma interface (`TextBuffer`) para que os
//! testes diferenciais e os benchmarks tratem cada estrutura da mesma forma.
//!
//! Convenções comuns a todas as implementações:
//! - Offsets são sempre em bytes UTF-8 (a unidade nativa do Rust e do Tree-sitter).
//! - Uma "linha" termina em `\n`. O documento tem `quantidade_de_\n + 1` linhas,
//!   como em qualquer editor (um documento vazio tem uma linha).
//! - Offsets UTF-16 existem porque o LSP (por padrão) e o `NSString` usam UTF-16.

pub mod crop_buffer;
pub mod gap_buffer;
pub mod piece_table;
pub mod ropey_buffer;
pub mod text_generator;

use std::ops::Range;

pub trait TextBuffer {
    /// Cópia imutável do documento para leitura em outra thread
    /// (parser, cliente LSP, busca). O custo de criá-la é o que a PoC mede.
    type Snapshot: Send + Sync + 'static;

    fn from_text(text: &str) -> Self;

    fn insert(&mut self, byte_offset: usize, text: &str);
    fn delete(&mut self, byte_range: Range<usize>);

    fn byte_length(&self) -> usize;
    fn line_count(&self) -> usize;

    /// Byte onde a linha começa.
    fn byte_offset_of_line(&self, line_index: usize) -> usize;
    /// Linha que contém o byte.
    fn line_of_byte_offset(&self, byte_offset: usize) -> usize;

    /// Offset UTF-16 absoluto (desde o início do documento).
    /// Necessário para `NSTextInputClient` e acessibilidade, que usam `NSRange`
    /// relativo ao documento inteiro.
    fn utf16_offset_of_byte_offset(&self, byte_offset: usize) -> usize;
    fn byte_offset_of_utf16_offset(&self, utf16_offset: usize) -> usize;

    /// Texto de um intervalo de linhas `[first_line, first_line + line_count)`.
    /// Simula a leitura do viewport pela camada de renderização.
    fn text_of_lines(&self, first_line: usize, line_count: usize) -> String;

    fn to_text(&self) -> String;

    fn snapshot(&self) -> Self::Snapshot;
}

/// Coluna UTF-16 relativa ao início da linha, que é o que o LSP usa em `Position`.
/// É genérica: deriva da coluna em bytes e do texto da própria linha.
pub fn utf16_column_in_line(line_text: &str, byte_column: usize) -> usize {
    line_text[..byte_column].encode_utf16().count()
}
