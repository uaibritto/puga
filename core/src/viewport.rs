//! Leitura por viewport (bloco 2, RENDERING.md §2).
//!
//! - Linhas exibidas = quebras de linha + 1: um arquivo vazio mostra 1 linha e uma
//!   quebra final gera a última linha, vazia.
//! - O texto de cada linha vai sem o terminador (`\n` ou `\r\n`); um `\r` isolado é
//!   entregue como está (o símbolo visível é só desenho, no Swift).
//! - O custo é proporcional ao trecho pedido: a rope localiza a linha em O(log n) e
//!   só os bytes entregues são copiados (no máximo `max_bytes_per_line` por linha,
//!   mais a extensão de um caractere composto).
//! - Um corte nunca divide um código Unicode e é estendido sobre marcas combinantes,
//!   seletores de variação, modificadores e sequências ZWJ (heurística sem tabela
//!   Unicode completa, que exigiria dependência nova). O trecho cortado vem marcado
//!   como `truncated`; a garantia completa de cluster é do chamador (Swift, E4).

use crop::RopeSlice;

use crate::Document;

/// Uma linha entregue pelo viewport.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ViewLine {
    /// Índice da linha exibida (0 = primeira).
    pub index: u64,
    /// Offset de byte do início da linha (sem o BOM).
    pub start_byte: u64,
    /// Início do texto desta linha em `Viewport::text`.
    pub text_start: u32,
    /// Bytes entregues (sem o terminador).
    pub text_len: u32,
    /// Tamanho total da linha em bytes (sem o terminador).
    pub byte_len: u64,
    /// Tamanho total da linha em unidades UTF-16 (sem o terminador).
    pub utf16_len: u64,
    /// A linha tem mais bytes do que os entregues.
    pub truncated: bool,
}

/// Resultado de uma leitura por viewport.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Viewport {
    pub first_line: u64,
    /// Total de linhas exibidas no documento.
    pub total_lines: u64,
    /// Texto UTF-8 das linhas entregues, concatenado.
    pub text: Vec<u8>,
    pub lines: Vec<ViewLine>,
}

/// Trecho de uma linha longa.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LineSlice {
    pub line: u64,
    /// Byte inicial do trecho dentro da linha.
    pub start: u64,
    pub text: Vec<u8>,
    /// Ainda há bytes da linha depois deste trecho.
    pub truncated: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ViewportError {
    LineOutOfRange { line: u64, total: u64 },
    /// O byte inicial pedido não é limite de caractere, ou passa do fim da linha.
    BadOffset { line: u64, offset: u64 },
}

impl Document {
    /// Total de linhas exibidas (quebras + 1).
    pub fn display_line_count(&self) -> u64 {
        let crop_lines = self.rope.line_len() as u64;
        let ends_with_newline = self.rope.byte_len() > 0 && self.rope.byte(self.rope.byte_len() - 1) == b'\n';
        if self.rope.byte_len() == 0 || ends_with_newline { crop_lines + 1 } else { crop_lines }
    }

    /// Conteúdo da linha exibida `index`, sem terminador.
    pub(crate) fn display_line(&self, index: u64) -> Option<RopeSlice<'_>> {
        let total = self.display_line_count();
        if index >= total {
            return None;
        }
        if (index as usize) < self.rope.line_len() {
            Some(self.rope.line(index as usize))
        } else {
            // Última linha vazia, depois de uma quebra final (ou documento vazio).
            Some(self.rope.byte_slice(self.rope.byte_len()..))
        }
    }

    /// Linhas `first..first+count` (limitadas ao total), cada uma com no máximo
    /// `max_bytes_per_line` bytes entregues (mais a extensão de um cluster).
    pub fn viewport(&self, first: u64, count: u32, max_bytes_per_line: u32) -> Result<Viewport, ViewportError> {
        let total = self.display_line_count();
        if first > total {
            return Err(ViewportError::LineOutOfRange { line: first, total });
        }
        let end = (first + count as u64).min(total);
        let mut text = Vec::new();
        let mut lines = Vec::with_capacity((end - first) as usize);
        for index in first..end {
            let line = self.display_line(index).expect("índice dentro do total");
            let cut = safe_cut(&line, 0, max_bytes_per_line as usize);
            let start = text.len();
            copy_bytes(&line.byte_slice(0..cut), &mut text);
            let start_byte = if (index as usize) < self.rope.line_len() { self.rope.byte_of_line(index as usize) } else { self.rope.byte_len() } as u64;
            lines.push(ViewLine {
                index,
                start_byte,
                text_start: start as u32,
                text_len: (text.len() - start) as u32,
                byte_len: line.byte_len() as u64,
                utf16_len: line.utf16_len() as u64,
                truncated: cut < line.byte_len(),
            });
        }
        Ok(Viewport { first_line: first, total_lines: total, text, lines })
    }

    /// Trecho da linha `line` a partir do byte `start` (limite de caractere), com no
    /// máximo `max_bytes` bytes (mais a extensão de um cluster).
    pub fn line_slice(&self, line: u64, start: u64, max_bytes: u32) -> Result<LineSlice, ViewportError> {
        let total = self.display_line_count();
        let content = self.display_line(line).ok_or(ViewportError::LineOutOfRange { line, total })?;
        let s = start as usize;
        if s > content.byte_len() || !content.is_char_boundary(s) {
            return Err(ViewportError::BadOffset { line, offset: start });
        }
        let cut = safe_cut(&content, s, max_bytes as usize);
        let mut text = Vec::with_capacity(cut - s);
        copy_bytes(&content.byte_slice(s..cut), &mut text);
        Ok(LineSlice { line, start, text, truncated: cut < content.byte_len() })
    }
}

// ───────────── índices UTF-16 para a acessibilidade (RENDERING.md §6) ─────────────
// Só operações que não podem entrar em pânico: as conversões do `crop` a partir de um
// índice UTF-16 arbitrário (que pode cair no meio de um par de surrogates) não são
// usadas; parte-se sempre de limites de linha, que são limites de byte válidos.

impl Document {
    /// Tamanho do documento em unidades UTF-16 (sem o BOM).
    pub fn utf16_len(&self) -> u64 {
        self.rope.utf16_len() as u64
    }

    /// Índice UTF-16 do início da linha exibida `line`.
    pub fn line_utf16_start(&self, line: u64) -> Result<u64, ViewportError> {
        let total = self.display_line_count();
        if line >= total {
            return Err(ViewportError::LineOutOfRange { line, total });
        }
        let byte = if (line as usize) < self.rope.line_len() { self.rope.byte_of_line(line as usize) } else { self.rope.byte_len() };
        Ok(self.rope.utf16_code_unit_of_byte(byte) as u64)
    }

    /// Linha exibida que contém o índice UTF-16 `index` (o terminador pertence à
    /// linha que ele encerra). Índices além do fim dão a última linha.
    pub fn line_of_utf16(&self, index: u64) -> u64 {
        let (mut lo, mut hi) = (0u64, self.display_line_count() - 1);
        while lo < hi {
            let mid = lo + (hi - lo).div_ceil(2);
            if self.line_utf16_start(mid).expect("dentro do total") <= index { lo = mid } else { hi = mid - 1 }
        }
        lo
    }
}

fn copy_bytes(slice: &RopeSlice<'_>, out: &mut Vec<u8>) {
    for chunk in slice.chunks() {
        out.extend_from_slice(chunk.as_bytes());
    }
}

/// Fim de corte seguro para `slice[start..]` com até `max` bytes: limite de
/// caractere, estendido sobre os códigos que se juntam ao anterior.
fn safe_cut(slice: &RopeSlice<'_>, start: usize, max: usize) -> usize {
    let len = slice.byte_len();
    let mut cut = start.saturating_add(max).min(len);
    if cut == len {
        return cut;
    }
    while cut > start && !slice.is_char_boundary(cut) {
        cut -= 1;
    }
    if cut == start {
        // Nem um caractere cabe no limite: entrega o primeiro inteiro.
        cut = start + 1;
        while cut < len && !slice.is_char_boundary(cut) {
            cut += 1;
        }
    }
    // Estende sobre códigos que se juntam ao cluster anterior.
    let mut prev = char_before(slice, cut);
    while let Some(next) = char_at(slice, cut) {
        let joins = is_extend(next)
            || prev == Some('\u{200D}')
            || (is_regional_indicator(next) && prev.is_some_and(is_regional_indicator) && odd_regional_run(slice, cut));
        if !joins {
            break;
        }
        cut += next.len_utf8();
        prev = Some(next);
    }
    cut
}

fn char_at(slice: &RopeSlice<'_>, at: usize) -> Option<char> {
    if at >= slice.byte_len() {
        return None;
    }
    let end = (at + 4).min(slice.byte_len());
    let mut buf = [0u8; 4];
    for (i, b) in (at..end).enumerate() {
        buf[i] = slice.byte(b);
    }
    let width = utf8_width(buf[0]);
    std::str::from_utf8(&buf[..width.min(end - at)]).ok()?.chars().next()
}

fn char_before(slice: &RopeSlice<'_>, at: usize) -> Option<char> {
    if at == 0 {
        return None;
    }
    let mut s = at - 1;
    while s > 0 && !slice.is_char_boundary(s) {
        s -= 1;
    }
    char_at(slice, s)
}

fn utf8_width(b: u8) -> usize {
    match b {
        0x00..=0x7F => 1,
        0xC0..=0xDF => 2,
        0xE0..=0xEF => 3,
        _ => 4,
    }
}

/// Códigos que nunca iniciam um cluster (subconjunto de Grapheme_Extend e afins).
fn is_extend(c: char) -> bool {
    matches!(c as u32,
        0x0300..=0x036F   // marcas combinantes
        | 0x0483..=0x0489
        | 0x0591..=0x05BD // hebraico
        | 0x0610..=0x061A | 0x064B..=0x065F | 0x0670 | 0x06D6..=0x06DC | 0x06DF..=0x06E4 // árabe
        | 0x0900..=0x0903 | 0x093A..=0x094F | 0x0951..=0x0957 | 0x0962..=0x0963 // devanágari
        | 0x0E31 | 0x0E34..=0x0E3A | 0x0E47..=0x0E4E // tailandês
        | 0x1AB0..=0x1AFF | 0x1DC0..=0x1DFF | 0x20D0..=0x20FF // marcas combinantes estendidas
        | 0x200C..=0x200D // ZWNJ, ZWJ
        | 0x3099..=0x309A // marcas de kana
        | 0xFE00..=0xFE0F // seletores de variação
        | 0xFE20..=0xFE2F
        | 0x1F3FB..=0x1F3FF // modificadores de tom de pele
        | 0xE0020..=0xE007F // tags (bandeiras de subdivisões)
        | 0xE0100..=0xE01EF // seletores de variação suplementares
    )
}

fn is_regional_indicator(c: char) -> bool {
    matches!(c as u32, 0x1F1E6..=0x1F1FF)
}

/// Há um número ímpar de indicadores regionais imediatamente antes de `at`
/// (o seguinte completa o par de uma bandeira)?
fn odd_regional_run(slice: &RopeSlice<'_>, mut at: usize) -> bool {
    let mut n = 0;
    while let Some(c) = char_before(slice, at) {
        if !is_regional_indicator(c) {
            break;
        }
        n += 1;
        at -= c.len_utf8();
    }
    n % 2 == 1
}
