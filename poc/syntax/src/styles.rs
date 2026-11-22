//! Spans de estilo: deslocamento pela edição (sem "piscar") e empacotamento para
//! a fronteira Rust → Swift (ADR 0002: dados de alto volume atravessam como
//! vetores de primitivos, nunca um registro por item).

use std::ops::Range;

use tree_sitter::InputEdit;

use crate::language::Style;
use crate::text::Revision;

/// Intervalo de bytes absolutos do documento com uma categoria de estilo.
/// Spans de um resultado são ordenados e não se sobrepõem.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StyleSpan {
    pub start: usize,
    pub end: usize,
    pub style: Style,
}

/// Desloca spans calculados numa revisão anterior para a revisão seguinte.
///
/// Regras (escolhidas para minimizar o "piscar" enquanto o reparse não chega):
/// - texto antes da edição não muda;
/// - texto depois da edição é deslocado pelo delta;
/// - texto apagado perde o estilo;
/// - texto inserido dentro de um span (ou que continua uma palavra no fim dele)
///   herda o estilo do span; nos demais casos fica sem estilo até o reparse.
pub fn shift_spans(spans: &mut Vec<StyleSpan>, edit: &InputEdit) {
    let start = edit.start_byte;
    let old_end = edit.old_end_byte;
    let new_end = edit.new_end_byte;
    let is_insertion = old_end == start && new_end > start;
    let continues_word = is_insertion && edit.new_end_position.row == edit.start_position.row;
    spans.retain_mut(|span| {
        let original = *span;
        span.start = if original.start < start {
            original.start
        } else if original.start >= old_end {
            original.start - old_end + new_end
        } else {
            // Começava dentro do trecho substituído: o texto novo fica sem estilo.
            new_end
        };
        span.end = if original.end <= start {
            // Digitação colada ao fim do span (sem quebra de linha) estende o span.
            if continues_word && original.end == start && original.start < start {
                new_end
            } else {
                original.end
            }
        } else if original.end >= old_end {
            original.end - old_end + new_end
        } else {
            start
        };
        span.start < span.end
    });
}

/// Mantém só os spans que tocam `viewport`, recortados a ele.
pub fn clip_spans(spans: &[StyleSpan], viewport: &Range<usize>, out: &mut Vec<StyleSpan>) {
    out.clear();
    let first = spans.partition_point(|span| span.end <= viewport.start);
    for span in &spans[first..] {
        if span.start >= viewport.end {
            break;
        }
        out.push(StyleSpan {
            start: span.start.max(viewport.start),
            end: span.end.min(viewport.end),
            style: span.style,
        });
    }
}

/// Formato empacotado que atravessaria a fronteira (insumo do contrato de
/// estilos do R4, **não** a decisão do contrato): cabeçalho com a revisão e o
/// byte base do viewport, e um `Vec<u32>` com triplas
/// `[início relativo, comprimento, estilo]`. 12 bytes por span.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PackedStyles {
    pub revision: Revision,
    pub base: u64,
    pub words: Vec<u32>,
}

impl PackedStyles {
    pub fn byte_size(&self) -> usize {
        16 + self.words.len() * 4
    }

    pub fn span_count(&self) -> usize {
        self.words.len() / 3
    }
}

/// Empacota com deslocamentos em **bytes UTF-8** relativos ao início do viewport.
pub fn pack_utf8(revision: Revision, base: usize, spans: &[StyleSpan]) -> PackedStyles {
    let mut words = Vec::with_capacity(spans.len() * 3);
    for span in spans {
        words.push((span.start - base) as u32);
        words.push((span.end - span.start) as u32);
        words.push(span.style as u32);
    }
    PackedStyles { revision, base: base as u64, words }
}

/// Empacota com deslocamentos em **unidades UTF-16** relativos ao início do
/// viewport, que é a unidade do `NSAttributedString`/Core Text. `text` é o texto
/// do viewport (começando em `base`). Uma passada pelo texto, O(bytes + spans).
pub fn pack_utf16(revision: Revision, base: usize, text: &str, spans: &[StyleSpan]) -> PackedStyles {
    let mut words = Vec::with_capacity(spans.len() * 3);
    let bytes = text.as_bytes();
    let mut byte = 0usize; // relativo a `base`
    let mut utf16 = 0usize;
    let advance_to = |target: usize, byte: &mut usize, utf16: &mut usize| {
        while *byte < target && *byte < bytes.len() {
            let lead = bytes[*byte];
            let (width, units) = match lead {
                0x00..=0x7F => (1, 1),
                0xC0..=0xDF => (2, 1),
                0xE0..=0xEF => (3, 1),
                _ => (4, 2),
            };
            *byte += width;
            *utf16 += units;
        }
    };
    for span in spans {
        advance_to(span.start - base, &mut byte, &mut utf16);
        let start16 = utf16;
        advance_to(span.end - base, &mut byte, &mut utf16);
        words.push(start16 as u32);
        words.push((utf16 - start16) as u32);
        words.push(span.style as u32);
    }
    PackedStyles { revision, base: base as u64, words }
}

/// Conversão para UTF-16 na thread principal, **linha a linha** (decisão da
/// validação, T5-UTF16 alternativa b): o núcleo e o worker continuam em bytes;
/// só as linhas visíveis são convertidas, no quadro.
///
/// Acrescenta a `out` quádruplas `[linha, início UTF-16, comprimento UTF-16,
/// estilo]`, com a coluna relativa ao início da linha. `line_text` é o texto da
/// linha sem o terminador, começando no byte absoluto `line_start`; `spans`
/// devem estar ordenados, sem sobreposição e recortados à linha.
pub fn utf16_line_runs(
    line: u32,
    line_start: usize,
    line_text: &str,
    spans: &[StyleSpan],
    out: &mut Vec<u32>,
) {
    let bytes = line_text.as_bytes();
    let (mut byte, mut unit) = (0usize, 0usize);
    let advance = |target: usize, byte: &mut usize, unit: &mut usize| {
        let target = target.min(bytes.len());
        while *byte < target {
            let (width, units) = match bytes[*byte] {
                0x00..=0x7F => (1, 1),
                0xC0..=0xDF => (2, 1),
                0xE0..=0xEF => (3, 1),
                _ => (4, 2),
            };
            *byte += width;
            *unit += units;
        }
    };
    for span in spans {
        if span.end <= span.start {
            continue;
        }
        advance(span.start.saturating_sub(line_start), &mut byte, &mut unit);
        let start16 = unit;
        advance(span.end.saturating_sub(line_start), &mut byte, &mut unit);
        if unit > start16 {
            out.extend([line, start16 as u32, (unit - start16) as u32, span.style as u32]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tree_sitter::Point;

    fn edit(start: usize, old_end: usize, new_end: usize) -> InputEdit {
        let p = |c| Point { row: 0, column: c };
        InputEdit {
            start_byte: start,
            old_end_byte: old_end,
            new_end_byte: new_end,
            start_position: p(start),
            old_end_position: p(old_end),
            new_end_position: p(new_end),
        }
    }

    fn span(start: usize, end: usize) -> StyleSpan {
        StyleSpan { start, end, style: Style::Keyword }
    }

    #[test]
    fn typing_inside_and_after_a_word_keeps_the_style() {
        let mut spans = vec![span(0, 3), span(5, 8)];
        shift_spans(&mut spans, &edit(1, 1, 2)); // dentro do primeiro
        assert_eq!(spans, vec![span(0, 4), span(6, 9)]);
        shift_spans(&mut spans, &edit(4, 4, 5)); // colado ao fim do primeiro
        assert_eq!(spans, vec![span(0, 5), span(7, 10)]);
    }

    #[test]
    fn deletion_shrinks_and_removes_spans() {
        let mut spans = vec![span(0, 3), span(5, 8), span(10, 12)];
        shift_spans(&mut spans, &edit(2, 9, 2));
        assert_eq!(spans, vec![span(0, 2), span(3, 5)]);
    }

    #[test]
    fn replacement_leaves_new_text_unstyled() {
        let mut spans = vec![span(0, 10)];
        shift_spans(&mut spans, &edit(2, 4, 7));
        // O trecho substituído fica dentro do span, como na digitação.
        assert_eq!(spans, vec![span(0, 13)]);
    }

    #[test]
    fn utf16_line_runs_count_multibyte_and_surrogates() {
        // bytes: a(0) 😀(1..5) é(5..7) 漢(7..10) b(10..11)
        let text = "a😀é漢b";
        let spans = [
            StyleSpan { start: 50, end: 55, style: Style::String },  // a😀
            StyleSpan { start: 55, end: 60, style: Style::Keyword }, // é漢
            StyleSpan { start: 60, end: 61, style: Style::Number },  // b
        ];
        let mut out = Vec::new();
        utf16_line_runs(3, 50, text, &spans, &mut out);
        assert_eq!(
            out,
            vec![
                3, 0, 3, Style::String as u32,
                3, 3, 2, Style::Keyword as u32,
                3, 5, 1, Style::Number as u32,
            ]
        );
        // Spans vazios e além do fim da linha não geram runs.
        out.clear();
        let spans = [
            StyleSpan { start: 51, end: 51, style: Style::String },
            StyleSpan { start: 61, end: 70, style: Style::String },
        ];
        utf16_line_runs(0, 50, text, &spans, &mut out);
        assert!(out.is_empty());
    }

    #[test]
    fn utf16_packing_counts_surrogate_pairs() {
        let text = "a😀é漢b";
        // bytes: a(0) 😀(1..5) é(5..7) 漢(7..10) b(10..11)
        let spans = [
            StyleSpan { start: 100 + 1, end: 100 + 5, style: Style::String },
            StyleSpan { start: 100 + 10, end: 100 + 11, style: Style::Number },
        ];
        let packed = pack_utf16(7, 100, text, &spans);
        assert_eq!(packed.words, vec![1, 2, Style::String as u32, 5, 1, Style::Number as u32]);
    }
}
