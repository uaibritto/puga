//! Testes diferenciais: cada implementação recebe a mesma sequência de edições
//! aleatórias que uma `String` de referência, e todas as consultas são
//! comparadas com o resultado calculado diretamente sobre a referência.

use poc_buffer::TextBuffer;
use poc_buffer::crop_buffer::CropBuffer;
use poc_buffer::gap_buffer::GapBuffer;
use poc_buffer::piece_table::PieceTable;
use poc_buffer::ropey_buffer::RopeyBuffer;
use poc_buffer::text_generator::{
    DeterministicRandom, EDIT_FRAGMENTS, floor_char_boundary, generate_source_text,
};

fn reference_line_starts(text: &str) -> Vec<usize> {
    std::iter::once(0).chain(text.match_indices('\n').map(|(i, _)| i + 1)).collect()
}

fn assert_matches_reference<B: TextBuffer>(buffer: &B, reference: &str, context: &str) {
    assert_eq!(buffer.to_text(), reference, "texto divergente ({context})");
    assert_eq!(buffer.byte_length(), reference.len(), "tamanho ({context})");

    let line_starts = reference_line_starts(reference);
    assert_eq!(buffer.line_count(), line_starts.len(), "quantidade de linhas ({context})");

    for (line_index, &start) in line_starts.iter().enumerate() {
        assert_eq!(buffer.byte_offset_of_line(line_index), start, "início da linha {line_index} ({context})");
    }

    // Conversões em todas as fronteiras de caractere (e no fim do texto).
    let mut utf16_offset = 0;
    let mut line_index = 0;
    for (byte_offset, character) in reference.char_indices().chain(std::iter::once((reference.len(), '\0'))) {
        while line_index + 1 < line_starts.len() && line_starts[line_index + 1] <= byte_offset {
            line_index += 1;
        }
        assert_eq!(buffer.line_of_byte_offset(byte_offset), line_index, "linha do byte {byte_offset} ({context})");
        assert_eq!(
            buffer.utf16_offset_of_byte_offset(byte_offset),
            utf16_offset,
            "byte→UTF-16 em {byte_offset} ({context})"
        );
        assert_eq!(
            buffer.byte_offset_of_utf16_offset(utf16_offset),
            byte_offset,
            "UTF-16→byte em {utf16_offset} ({context})"
        );
        utf16_offset += character.len_utf16();
    }

    let total_lines = line_starts.len();
    for first_line in [0, total_lines / 2, total_lines.saturating_sub(1)] {
        let end = line_starts.get(first_line + 3).copied().unwrap_or(reference.len());
        assert_eq!(
            buffer.text_of_lines(first_line, 3),
            &reference[line_starts[first_line]..end],
            "viewport na linha {first_line} ({context})"
        );
    }
}

fn run_random_edits<B: TextBuffer>(seed: u64, initial_bytes: usize, edit_count: usize, check_every: usize) {
    let mut reference = generate_source_text(initial_bytes, seed);
    let mut buffer = B::from_text(&reference);
    let mut random = DeterministicRandom::new(seed ^ 0x9E37_79B9_7F4A_7C15);
    assert_matches_reference(&buffer, &reference, "inicial");

    for edit_number in 0..edit_count {
        let offset = floor_char_boundary(&reference, random.below(reference.len() + 1));
        if random.below(3) == 0 && !reference.is_empty() {
            let length = random.below(40);
            let end = floor_char_boundary(&reference, (offset + length).min(reference.len()));
            buffer.delete(offset..end);
            reference.replace_range(offset..end, "");
        } else {
            let fragment = EDIT_FRAGMENTS[random.below(EDIT_FRAGMENTS.len())];
            buffer.insert(offset, fragment);
            reference.insert_str(offset, fragment);
        }
        if edit_number % check_every == 0 {
            assert_matches_reference(&buffer, &reference, &format!("seed {seed}, edição {edit_number}"));
        }
    }
    assert_matches_reference(&buffer, &reference, &format!("seed {seed}, final"));
}

/// Digitação sequencial seguida de apagamento: o padrão mais comum de uso.
fn run_typing_then_backspace<B: TextBuffer>() {
    let mut reference = generate_source_text(2_000, 7);
    let mut buffer = B::from_text(&reference);
    let mut cursor = floor_char_boundary(&reference, reference.len() / 2);
    for character in "fn main() {\n    println!(\"olá 🚀\");\n}\n".chars() {
        let mut encoded = [0u8; 4];
        let fragment = character.encode_utf8(&mut encoded);
        buffer.insert(cursor, fragment);
        reference.insert_str(cursor, fragment);
        cursor += fragment.len();
    }
    assert_matches_reference(&buffer, &reference, "após digitar");
    for _ in 0..10 {
        let previous = floor_char_boundary(&reference, cursor - 1);
        buffer.delete(previous..cursor);
        reference.replace_range(previous..cursor, "");
        cursor = previous;
    }
    assert_matches_reference(&buffer, &reference, "após apagar");
}

fn run_edge_cases<B: TextBuffer>() {
    for initial in ["", "\n", "a", "🚀", "a\nb", "\n\n\n", "linha sem quebra final"] {
        let mut buffer = B::from_text(initial);
        let mut reference = initial.to_owned();
        assert_matches_reference(&buffer, &reference, &format!("borda {initial:?}"));
        buffer.insert(reference.len(), "\n👩‍💻");
        reference.push_str("\n👩‍💻");
        assert_matches_reference(&buffer, &reference, &format!("borda {initial:?} + inserção"));
        buffer.delete(0..reference.len());
        reference.clear();
        assert_matches_reference(&buffer, &reference, &format!("borda {initial:?} esvaziado"));
    }
}

macro_rules! differential_tests {
    ($module:ident, $buffer:ty) => {
        mod $module {
            use super::*;

            #[test]
            fn edge_cases() {
                run_edge_cases::<$buffer>();
            }

            #[test]
            fn typing_then_backspace() {
                run_typing_then_backspace::<$buffer>();
            }

            #[test]
            fn random_edits_small_documents() {
                for seed in 1..=40 {
                    run_random_edits::<$buffer>(seed, 300, 300, 25);
                }
            }

            #[test]
            fn random_edits_medium_document() {
                // Maior que o intervalo de checkpoints e que o gap mínimo.
                run_random_edits::<$buffer>(1234, 20_000, 2_000, 500);
            }

            #[test]
            fn snapshot_is_isolated_from_later_edits() {
                let mut buffer = <$buffer>::from_text("texto original\n");
                let snapshot = buffer.snapshot();
                buffer.insert(0, "mudança ");
                let snapshot_text = snapshot_to_text(&snapshot);
                assert_eq!(snapshot_text, "texto original\n");
                assert_eq!(buffer.to_text(), "mudança texto original\n");
            }
        }
    };
}

trait SnapshotText {
    fn snapshot_text(&self) -> String;
}
impl SnapshotText for ropey::Rope {
    fn snapshot_text(&self) -> String {
        self.to_string()
    }
}
impl SnapshotText for crop::Rope {
    fn snapshot_text(&self) -> String {
        self.to_string()
    }
}
impl SnapshotText for std::sync::Arc<str> {
    fn snapshot_text(&self) -> String {
        self.to_string()
    }
}
impl SnapshotText for poc_buffer::piece_table::PieceTableSnapshot {
    fn snapshot_text(&self) -> String {
        self.to_text()
    }
}
fn snapshot_to_text<S: SnapshotText>(snapshot: &S) -> String {
    snapshot.snapshot_text()
}

differential_tests!(ropey_buffer, RopeyBuffer);
differential_tests!(crop_buffer, CropBuffer);
differential_tests!(gap_buffer, GapBuffer);
differential_tests!(piece_table, PieceTable);
