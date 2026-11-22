//! C4.6 — Sem "piscar" (e C4.9 para as quatro gramáticas).
//!
//! Simulação determinística quadro a quadro: a cada edição dentro do viewport, o
//! quadro seguinte é desenhado **antes** de o reparse chegar. Verifica:
//! - o viewport nunca fica sem estilos;
//! - todo byte fora do trecho editado mantém exatamente o estilo que tinha no
//!   quadro anterior (os spans antigos são deslocados pela edição);
//! - quando o resultado novo chega, ele substitui os spans e coincide com o
//!   destaque calculado sobre a árvore atual.
//!
//! Mede também quantos bytes do viewport mudam de estilo quando o resultado novo
//! chega (a "correção" visível que o usuário perceberia).

use std::ops::Range;

use poc_syntax::generator::{DeterministicRandom, edit_fragments, generate_document};
use poc_syntax::language::{LanguageId, Style};
use poc_syntax::styles::StyleSpan;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::{Document, Snapshot};
use poc_syntax::worker::{HighlightResult, StyleView, WorkerTiming};

fn style_at(spans: &[StyleSpan], byte: usize) -> Option<Style> {
    let index = spans.partition_point(|span| span.end <= byte);
    spans.get(index).filter(|span| span.start <= byte).map(|span| span.style)
}

fn result(state: &mut SyntaxState, snapshot: &Snapshot, viewport: Range<usize>) -> HighlightResult {
    HighlightResult {
        revision: snapshot.revision(),
        spans: state.highlight(snapshot, viewport.clone()),
        viewport,
        timing: WorkerTiming::default(),
        info: Default::default(),
    }
}

fn floor_boundary(document: &Document, mut byte: usize) -> usize {
    while !document.is_char_boundary(byte) {
        byte -= 1;
    }
    byte
}

#[derive(Default, Debug)]
struct FlickerStats {
    frames: usize,
    frames_without_styles: usize,
    max_pending_edits: usize,
    results_delivered: usize,
    corrected_bytes: usize,
    viewport_bytes_at_delivery: usize,
    /// Resultados novos sem nenhum span (a gramática não destacou nada no
    /// viewport, por exemplo depois de um `/*` sem fechamento no Rust).
    empty_results: usize,
}

fn run(language: LanguageId, seed: u64) -> FlickerStats {
    let text = generate_document(language, 64 * 1024);
    let mut document = Document::new(&text);
    let mut state = SyntaxState::new(language);
    let snapshot = document.snapshot();
    state.parse(&snapshot);
    let mut viewport = document.byte_of_line(200)..document.byte_of_line(260);
    let mut view = StyleView::new();
    assert!(view.accept(result(&mut state, &snapshot, viewport.clone())));
    let mut previous = Vec::new();
    view.viewport_spans(&viewport, &mut previous);
    assert!(!previous.is_empty());

    let mut random = DeterministicRandom::new(seed);
    let fragments = edit_fragments(language);
    let mut stats = FlickerStats::default();
    let mut frame = Vec::new();
    for _ in 0..400 {
        // Edição dentro do viewport: digitação, apagar ou colar um fragmento.
        let position = floor_boundary(&document, viewport.start + random.below(viewport.len()));
        let (range, inserted) = match random.below(10) {
            0..=6 => (position..position, fragments[random.below(fragments.len())]),
            _ => {
                let end = floor_boundary(&document, (position + 1 + random.below(6)).min(viewport.end));
                (position..end.max(position), "")
            }
        };
        let edit = document.replace(range, inserted);
        state.edit(&edit);
        view.record_edit(document.revision(), edit);
        let delta = edit.new_end_byte as isize - edit.old_end_byte as isize;
        viewport.end = (viewport.end as isize + delta) as usize;
        viewport.end = floor_boundary(&document, viewport.end.min(document.byte_len()));

        // Quadro desenhado antes do reparse.
        view.viewport_spans(&viewport, &mut frame);
        stats.frames += 1;
        stats.max_pending_edits = stats.max_pending_edits.max(view.pending_edit_count());
        // "Piscar" do mecanismo: o quadro anterior tinha estilos e este não.
        // (Um resultado vazio vindo da gramática é contado à parte.)
        if frame.is_empty() && !previous.is_empty() {
            stats.frames_without_styles += 1;
        }
        for byte in viewport.clone() {
            let before = if byte < edit.start_byte {
                Some(byte)
            } else if byte >= edit.new_end_byte {
                Some(byte - edit.new_end_byte + edit.old_end_byte)
            } else {
                None // texto inserido: pode herdar o estilo do span ou ficar sem
            };
            if let Some(before) = before {
                assert_eq!(
                    style_at(&frame, byte),
                    style_at(&previous, before),
                    "{}: byte {byte} mudou de estilo sem novo resultado",
                    language.name()
                );
            }
        }

        // 40% das vezes o resultado chega antes do próximo quadro.
        if random.chance(40) {
            let snapshot = document.snapshot();
            state.parse(&snapshot);
            let fresh = result(&mut state, &snapshot, viewport.clone());
            let expected = fresh.spans.clone();
            if fresh.spans.is_empty() {
                stats.empty_results += 1;
            }
            assert!(view.accept(fresh));
            let mut delivered = Vec::new();
            view.viewport_spans(&viewport, &mut delivered);
            assert_eq!(delivered, expected, "{}: resultado novo não aplicado", language.name());
            stats.results_delivered += 1;
            stats.viewport_bytes_at_delivery += viewport.len();
            stats.corrected_bytes +=
                viewport.clone().filter(|&b| style_at(&frame, b) != style_at(&delivered, b)).count();
            frame = delivered;
        }
        std::mem::swap(&mut previous, &mut frame);
    }
    stats
}

#[test]
fn viewport_never_loses_styles_all_languages() {
    for language in LanguageId::ALL_HOSTS {
        for seed in 1..=3 {
            let stats = run(language, seed);
            eprintln!(
                "[C4.6] {}: semente {seed}: {} quadros, {} sem estilos, até {} edições pendentes, \
                 {} resultados entregues ({} vazios por causa da gramática), \
                 {:.2}% dos bytes do viewport corrigidos na entrega",
                language.name(),
                stats.frames,
                stats.frames_without_styles,
                stats.max_pending_edits,
                stats.results_delivered,
                stats.empty_results,
                100.0 * stats.corrected_bytes as f64 / stats.viewport_bytes_at_delivery.max(1) as f64,
            );
            assert_eq!(stats.frames_without_styles, 0);
        }
    }
}
