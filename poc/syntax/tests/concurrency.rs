//! C4.7 — Concorrência: edição contínua na thread principal com parsing em
//! paralelo, sem lock no caminho da tecla; resultados de revisões antigas nunca
//! são aplicados; reparse superado é cancelado.

use std::time::{Duration, Instant};

use poc_syntax::generator::{DeterministicRandom, edit_fragments, generate_document};
use poc_syntax::language::LanguageId;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::Document;
use poc_syntax::worker::{HighlightResult, StyleView, SyntaxClient, WorkerTiming};

fn empty_result(revision: u64) -> HighlightResult {
    HighlightResult { revision, viewport: 0..0, spans: Vec::new(), timing: WorkerTiming::default(), info: Default::default() }
}

#[test]
fn stale_results_are_never_applied() {
    let mut view = StyleView::new();
    assert!(view.accept(empty_result(3)));
    assert!(!view.accept(empty_result(2)), "revisão antiga aceita");
    assert!(!view.accept(empty_result(3)), "revisão repetida aceita");
    assert_eq!(view.displayed_revision(), Some(3));
    assert!(view.accept(empty_result(5)));
    assert_eq!(view.rejected_stale(), 2);
}

/// Edição contínua (sem pausas) enquanto o worker reparseia. Em cada quadro:
/// a revisão exibida nunca retrocede e o viewport nunca fica sem estilos. No
/// fim, o resultado exibido coincide com o destaque de um parse do zero.
#[test]
fn continuous_editing_with_background_parsing() {
    for language in LanguageId::ALL_HOSTS {
        let size = if cfg!(debug_assertions) { 128 * 1024 } else { 1024 * 1024 };
        let text = generate_document(language, size);
        let mut document = Document::new(&text);
        let first_line = document.line_len() / 2;
        let mut viewport = document.byte_of_line(first_line)..document.byte_of_line(first_line + 60);
        let mut client = SyntaxClient::open(language, document.snapshot(), viewport.clone());
        client.wait_for(0, Duration::from_secs(30)).expect("resultado inicial");

        let mut random = DeterministicRandom::new(7);
        let fragments = edit_fragments(language);
        let mut last_revision = 0;
        let mut accepted_revisions = Vec::new();
        let mut frame = Vec::new();
        let mut frames_without_styles = 0;
        let mut slowest_send = Duration::ZERO;
        let edits = 2000;
        for _ in 0..edits {
            let mut position = viewport.start + random.below(viewport.len());
            while !document.is_char_boundary(position) {
                position -= 1;
            }
            let fragment = if random.chance(85) { fragments[random.below(6)] } else { "" };
            let range = if fragment.is_empty() {
                let mut end = (position + 1).min(viewport.end);
                while !document.is_char_boundary(end) {
                    end += 1;
                }
                position..end
            } else {
                position..position
            };
            let edit = document.replace(range, fragment);
            viewport.end = (viewport.end as isize + edit.new_end_byte as isize
                - edit.old_end_byte as isize) as usize;
            let snapshot = document.snapshot();
            let start = Instant::now();
            client.did_edit(snapshot, edit, viewport.clone());
            slowest_send = slowest_send.max(start.elapsed());

            if client.poll() {
                let revision = client.view.displayed_revision().unwrap();
                assert!(revision > last_revision, "revisão exibida retrocedeu");
                last_revision = revision;
                accepted_revisions.push(revision);
            }
            client.view.viewport_spans(&viewport, &mut frame);
            if frame.is_empty() {
                frames_without_styles += 1;
            }
        }
        let final_revision = document.revision();
        client.wait_for(final_revision, Duration::from_secs(30)).expect("resultado final");
        let displayed = client.displayed().unwrap().clone();
        assert_eq!(displayed.revision, final_revision);
        let snapshot = document.snapshot();
        let mut fresh = SyntaxState::new(language);
        fresh.parse(&snapshot);
        let expected = fresh.highlight(&snapshot, viewport.clone());
        let rejected = client.view.rejected_stale();
        let stats = client.worker.shutdown();
        eprintln!(
            "[C4.7] {}: {edits} edições sem pausa; {} resultados produzidos, {} requisições \
             coalescidas, {} reparses cancelados, {} resultados antigos rejeitados; envio mais \
             lento na thread principal: {:?}; quadros sem estilo: {frames_without_styles}",
            language.name(),
            stats.results,
            stats.coalesced_requests,
            stats.cancelled_parses,
            rejected,
            slowest_send,
        );
        assert_eq!(frames_without_styles, 0);
        assert!(accepted_revisions.windows(2).all(|pair| pair[0] < pair[1]));
        // O teste diferencial cobre a igualdade das árvores; aqui, o destaque final
        // tem de bater com o parse do zero (código com erro pode divergir: ver C4.5).
        if !fresh.any_error() {
            assert_eq!(displayed.spans, expected, "{}: destaque final ≠ do zero", language.name());
        }
        // Folga grande: detecta bloqueio (esperar um parse), não mede latência.
        assert!(slowest_send < Duration::from_millis(20), "envio bloqueou: {slowest_send:?}");
    }
}

/// Uma edição cara (colar um bloco grande de código no início) seguida logo de
/// outra que a desfaz: o reparse da primeira é abandonado e o resultado dela
/// nunca é exibido.
#[test]
fn superseded_reparse_is_cancelled() {
    let paste = generate_document(LanguageId::Rust, if cfg!(debug_assertions) { 512 } else { 4096 } * 1024);
    let mut document = Document::new(&generate_document(LanguageId::Rust, 64 * 1024));
    let viewport = 0..document.byte_of_line(60);
    let mut client = SyntaxClient::open(LanguageId::Rust, document.snapshot(), viewport.clone());
    client.wait_for(0, Duration::from_secs(60)).expect("resultado inicial");

    let edit = document.replace(0..0, &paste);
    client.did_edit(document.snapshot(), edit, viewport.clone());
    std::thread::sleep(Duration::from_millis(20)); // o worker já está no reparse da colagem
    let edit = document.replace(0..paste.len(), "");
    client.did_edit(document.snapshot(), edit, viewport.clone());

    let mut accepted = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(60);
    while client.view.displayed_revision() != Some(2) && Instant::now() < deadline {
        if client.poll() {
            accepted.push(client.view.displayed_revision().unwrap());
        }
        std::thread::sleep(Duration::from_millis(1));
    }
    let stats = client.worker.shutdown();
    eprintln!(
        "[C4.7] cancelamento: {} reparses cancelados, revisões exibidas {accepted:?}",
        stats.cancelled_parses
    );
    assert_eq!(accepted, vec![2], "a revisão superada foi exibida");
    assert!(stats.cancelled_parses >= 1, "o reparse superado não foi cancelado");
}
