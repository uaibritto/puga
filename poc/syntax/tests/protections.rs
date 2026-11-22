//! Testes direcionados das alterações de implementação (pós-validação):
//! orçamento de memória e degradação, proteção contra gramática que não
//! reconhece o arquivo, proteção contra resultados destrutivos e conversão
//! UTF-16 por linha na thread principal.

use std::ops::Range;
use std::time::Duration;

use poc_syntax::generator::generate_document;
use poc_syntax::language::{LanguageId, Style};
use poc_syntax::policy::{DegradeReason, HighlightBudget, HighlightMode};
use poc_syntax::styles::StyleSpan;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::{Document, Snapshot};
use poc_syntax::worker::{
    CancelPolicy, GUARD_MAX_CONSECUTIVE, HighlightResult, ResultInfo, StyleView, SyntaxClient,
    Utf16Scratch, WorkerTiming,
};

const WAIT: Duration = Duration::from_secs(60);

fn open(language: LanguageId, budget: HighlightBudget, document: &Document, viewport: Range<usize>) -> SyntaxClient {
    let mut client = SyntaxClient::open_with_budget(
        language,
        CancelPolicy::default(),
        budget,
        document.snapshot(),
        viewport,
    );
    client.wait_for(document.revision(), WAIT).expect("primeiro resultado");
    client
}

fn info(client: &SyntaxClient) -> ResultInfo {
    client.view.displayed_info().expect("resultado exibido")
}

fn spans(client: &SyntaxClient, viewport: &Range<usize>) -> Vec<StyleSpan> {
    let mut out = Vec::new();
    client.view.viewport_spans(viewport, &mut out);
    out
}

fn styled(spans: &[StyleSpan]) -> usize {
    spans.iter().map(|span| span.end - span.start).sum()
}

/// Viewport de 60 linhas a partir da linha `first`.
fn viewport(document: &Document, first: usize) -> Range<usize> {
    document.byte_of_line(first)..document.byte_of_line(first + 60)
}

/// Bytes em que dois conjuntos de spans dão o mesmo estilo (ou nenhum), sobre
/// `range`.
fn agreement(a: &[StyleSpan], b: &[StyleSpan], range: &Range<usize>) -> f64 {
    let style_at = |spans: &[StyleSpan], byte: usize| {
        let i = spans.partition_point(|s| s.end <= byte);
        spans.get(i).filter(|s| s.start <= byte).map(|s| s.style)
    };
    let same = range.clone().filter(|&byte| style_at(a, byte) == style_at(b, byte)).count();
    same as f64 / range.len() as f64
}

// ---------- 1. Orçamento de memória e degradação progressiva ----------

#[test]
fn window_mode_matches_full_highlight_in_the_middle_of_valid_code() {
    for language in [LanguageId::Rust, LanguageId::TypeScript, LanguageId::Swift, LanguageId::Markdown] {
        // Markdown acima de 256 KiB já cai na janela com o orçamento padrão.
        let size = if language == LanguageId::Markdown { 128 << 10 } else { 512 << 10 };
        let text = generate_document(language, size);
        let document = Document::new(&text);
        let view = viewport(&document, document.line_len() / 2);

        let full = open(language, HighlightBudget::default(), &document, view.clone());
        // Orçamento minúsculo: o mesmo documento cai no modo janela.
        let small = HighlightBudget { per_document: 1 << 20, markdown_full_limit: 16 << 10, ..HighlightBudget::default() };
        let window = open(language, small, &document, view.clone());

        assert_eq!(info(&full).mode, HighlightMode::Full, "{}", language.name());
        assert_eq!(info(&window).mode, HighlightMode::Window, "{}", language.name());
        assert_eq!(info(&window).reason, DegradeReason::MemoryBudget);
        let (a, b) = (spans(&full, &view), spans(&window, &view));
        assert!(styled(&b) > 0, "{}: janela sem estilos", language.name());
        let same = agreement(&a, &b, &view);
        assert!(same >= 0.98, "{}: janela concorda em só {:.1}% dos bytes", language.name(), same * 100.0);
    }
}

#[test]
fn pasting_past_the_limit_degrades_and_shrinking_restores_full_mode() {
    let language = LanguageId::Rust;
    let budget = HighlightBudget { per_document: 47 * (256 << 10), ..HighlightBudget::default() }; // 256 KiB
    let mut document = Document::new(&generate_document(language, 128 << 10));
    let view = viewport(&document, 10);
    let mut client = open(language, budget, &document, view.clone());
    assert_eq!(info(&client).mode, HighlightMode::Full);

    // Colar 200 KiB no fim: passa do limite.
    let paste = generate_document(language, 200 << 10);
    let end = document.byte_len();
    let edit = document.replace(end..end, &paste);
    client.did_edit(document.snapshot(), edit, view.clone());
    client.wait_for(document.revision(), WAIT).unwrap();
    assert_eq!(info(&client).mode, HighlightMode::Window);
    assert!(styled(&spans(&client, &view)) > 0, "modo janela sem estilos");

    // Desfazer a colagem: volta ao modo completo (bem abaixo do limite).
    let edit = document.replace(end..document.byte_len(), "");
    client.did_edit(document.snapshot(), edit, view.clone());
    client.wait_for(document.revision(), WAIT).unwrap();
    assert_eq!(info(&client).mode, HighlightMode::Full);

    // O destaque continua correto depois das transições.
    let mut fresh = SyntaxState::new(language);
    let snapshot = document.snapshot();
    fresh.parse(&snapshot);
    assert_eq!(spans(&client, &view), fresh.highlight(&snapshot, view.clone()));
}

#[test]
fn documents_past_the_window_limit_are_not_highlighted() {
    let language = LanguageId::Rust;
    let budget = HighlightBudget { per_document: 47 * (16 << 10), window_limit: 64 << 10, ..HighlightBudget::default() };
    let document = Document::new(&generate_document(language, 128 << 10));
    let view = viewport(&document, 0);
    let client = open(language, budget, &document, view.clone());
    assert_eq!(info(&client).mode, HighlightMode::Off);
    assert_eq!(info(&client).reason, DegradeReason::TooLarge);
    assert!(spans(&client, &view).is_empty());
}

// ---------- 2. Gramática com alta proporção de erros ----------

fn garbage(bytes: usize) -> String {
    let unit = "@@ ### $$ :: ?? !! ¨¨ %% <<< >>> ~~\n";
    unit.repeat(bytes / unit.len() + 1)
}

#[test]
fn error_fraction_distinguishes_valid_code_from_unrecognized_files() {
    let mut state = SyntaxState::new(LanguageId::Rust);
    state.parse(&Document::new(&generate_document(LanguageId::Rust, 64 << 10)).snapshot());
    assert_eq!(state.error_fraction(), 0.0);

    let mut state = SyntaxState::new(LanguageId::Rust);
    state.parse(&Document::new(&garbage(64 << 10)).snapshot());
    assert!(state.error_fraction() > 0.5, "fração {}", state.error_fraction());

    // Um erro de digitação isolado num arquivo grande fica muito abaixo do limite.
    let mut text = generate_document(LanguageId::Rust, 64 << 10);
    let half = (0..=text.len() / 2).rev().find(|&i| text.is_char_boundary(i)).unwrap();
    let middle = text[..half].rfind('\n').unwrap() + 1;
    text.insert_str(middle, "fn (");
    let mut state = SyntaxState::new(LanguageId::Rust);
    state.parse(&Document::new(&text).snapshot());
    assert!(state.error_fraction() < 0.5, "fração {}", state.error_fraction());
}

#[test]
fn unrecognized_file_turns_highlighting_off_until_reopened() {
    let language = LanguageId::Rust;
    let mut document = Document::new(&garbage(64 << 10));
    let view = viewport(&document, 0);
    let mut client = open(language, HighlightBudget::default(), &document, view.clone());
    assert_eq!(info(&client).mode, HighlightMode::Off);
    assert_eq!(info(&client).reason, DegradeReason::GrammarErrors);
    assert!(spans(&client, &view).is_empty());

    // Trocar o conteúdo por código válido não religa (decisão: só ao reabrir).
    let valid = generate_document(language, 32 << 10);
    let edit = document.replace(0..document.byte_len(), &valid);
    client.did_edit(document.snapshot(), edit, view.clone());
    client.wait_for(document.revision(), WAIT).unwrap();
    assert_eq!(info(&client).reason, DegradeReason::GrammarErrors);

    // Reabrir avalia de novo.
    let reopened = open(language, HighlightBudget::default(), &document, view.clone());
    assert_eq!(info(&reopened).mode, HighlightMode::Full);
}

#[test]
fn typing_errors_do_not_turn_highlighting_off() {
    let language = LanguageId::Rust;
    let mut document = Document::new(&generate_document(language, 64 << 10));
    let view = viewport(&document, 20);
    let mut client = open(language, HighlightBudget::default(), &document, view.clone());
    // Abrir um comentário de bloco deixa o resto do arquivo num estado estranho.
    let at = view.start;
    let edit = document.replace(at..at, "/* ");
    client.did_edit(document.snapshot(), edit, view.clone());
    client.wait_for(document.revision(), WAIT).unwrap();
    assert_eq!(info(&client).mode, HighlightMode::Full);
}

#[test]
fn slow_reparses_degrade_to_window_and_idle_restores_full_mode() {
    let language = LanguageId::Rust;
    // Todo reparse incremental conta como lento; 3 seguidos degradam.
    let budget = HighlightBudget {
        slow_reparse: Duration::ZERO,
        slow_reparse_count: 3,
        slow_retry_idle: Duration::from_millis(300),
        ..HighlightBudget::default()
    };
    let mut document = Document::new(&generate_document(language, 64 << 10));
    let view = viewport(&document, 20);
    let mut client = open(language, budget, &document, view.clone());
    let type_one = |client: &mut SyntaxClient, document: &mut Document| {
        let at = view.start;
        let edit = document.replace(at..at, " ");
        client.did_edit(document.snapshot(), edit, view.clone());
        client.wait_for(document.revision(), WAIT).unwrap();
    };
    for _ in 0..3 {
        type_one(&mut client, &mut document);
        assert_eq!(info(&client).mode, HighlightMode::Full);
    }
    type_one(&mut client, &mut document);
    assert_eq!(info(&client).mode, HighlightMode::Window);
    assert_eq!(info(&client).reason, DegradeReason::SlowReparse);
    assert!(styled(&spans(&client, &view)) > 0);

    // Ocioso além do tempo de nova tentativa: a próxima tecla volta ao completo.
    std::thread::sleep(Duration::from_millis(600));
    type_one(&mut client, &mut document);
    assert_eq!(info(&client).mode, HighlightMode::Full);
    let mut fresh = SyntaxState::new(language);
    let snapshot = document.snapshot();
    fresh.parse(&snapshot);
    assert_eq!(spans(&client, &view), fresh.highlight(&snapshot, view.clone()));
}

// ---------- 3. Resultados destrutivos ----------

fn result(revision: u64, viewport: Range<usize>, spans: Vec<StyleSpan>, has_error: bool) -> HighlightResult {
    HighlightResult {
        revision,
        viewport,
        spans,
        timing: WorkerTiming::default(),
        info: ResultInfo { has_error, ..ResultInfo::default() },
    }
}

fn keyword(start: usize, end: usize) -> StyleSpan {
    StyleSpan { start, end, style: Style::Keyword }
}

fn many_spans() -> Vec<StyleSpan> {
    (0..20).map(|i| keyword(i * 10, i * 10 + 8)).collect() // 160 bytes com estilo
}

#[test]
fn destructive_result_on_erroneous_tree_keeps_previous_styles_and_advances() {
    let mut view = StyleView::new();
    assert!(view.accept(result(1, 0..200, many_spans(), false)));
    // Uma inserção de 1 byte no começo, depois um resultado quase vazio, com erro.
    let mut document = Document::new(&"x".repeat(200));
    let edit = document.replace(0..0, "y");
    view.record_edit(2, edit);
    assert!(view.accept(result(2, 0..201, vec![keyword(0, 5)], true)));
    assert_eq!(view.guarded(), 1);
    assert_eq!(view.displayed_revision(), Some(2));
    assert_eq!(view.pending_edit_count(), 0);
    let mut shown = Vec::new();
    view.viewport_spans(&(0..201), &mut shown);
    let expected: Vec<_> = many_spans().into_iter().map(|s| keyword(s.start + 1, s.end + 1)).collect();
    assert_eq!(shown, expected, "estilos anteriores, deslocados pela edição");
}

#[test]
fn guard_does_not_apply_to_clean_trees_mode_changes_or_small_losses() {
    // Árvore sem erro: o resultado vale como veio (pode ser apagamento legítimo).
    let mut view = StyleView::new();
    view.accept(result(1, 0..200, many_spans(), false));
    view.accept(result(2, 0..200, vec![], false));
    assert_eq!(view.guarded(), 0);

    // Perda menor que a metade: aceito.
    let mut view = StyleView::new();
    view.accept(result(1, 0..200, many_spans(), false));
    view.accept(result(2, 0..200, many_spans()[..12].to_vec(), true));
    assert_eq!(view.guarded(), 0);

    // Mudança de modo (ex.: desligado por gramática): aceito.
    let mut view = StyleView::new();
    view.accept(result(1, 0..200, many_spans(), false));
    let mut off = result(2, 0..200, vec![], true);
    off.info.mode = HighlightMode::Off;
    view.accept(off);
    assert_eq!(view.guarded(), 0);

    // Rolagem para uma região que a tela não tinha: nada a proteger.
    let mut view = StyleView::new();
    view.accept(result(1, 0..200, many_spans(), false));
    view.accept(result(2, 1_000..1_200, vec![], true));
    assert_eq!(view.guarded(), 0);
}

#[test]
fn guard_gives_up_after_consecutive_protections() {
    let mut view = StyleView::new();
    view.accept(result(1, 0..200, many_spans(), false));
    for revision in 2..2 + GUARD_MAX_CONSECUTIVE as u64 {
        view.accept(result(revision, 0..200, vec![], true));
    }
    assert_eq!(view.guarded(), GUARD_MAX_CONSECUTIVE as u64);
    let next = 2 + GUARD_MAX_CONSECUTIVE as u64;
    view.accept(result(next, 0..200, vec![], true));
    assert_eq!(view.guarded(), GUARD_MAX_CONSECUTIVE as u64, "a proteção não pode prender a tela");
    let mut shown = Vec::new();
    view.viewport_spans(&(0..200), &mut shown);
    assert!(shown.is_empty());
}

// ---------- 4. UTF-16 por linha na thread principal ----------

/// Referência lenta: para cada byte com estilo, sua posição UTF-16 na linha.
fn reference_utf16(snapshot: &Snapshot, spans: &[StyleSpan], lines: Range<usize>) -> Vec<(u32, u32, u32)> {
    let mut out = Vec::new(); // (linha, unidade UTF-16, estilo) por unidade
    for line in lines.clone() {
        let range = snapshot.line_range(line);
        let text = snapshot.slice_to_string(range.clone());
        let mut unit = 0u32;
        for (offset, ch) in text.char_indices() {
            let byte = range.start + offset;
            let i = spans.partition_point(|s| s.end <= byte);
            if let Some(span) = spans.get(i).filter(|s| s.start <= byte) {
                for k in 0..ch.len_utf16() as u32 {
                    out.push(((line - lines.start) as u32, unit + k, span.style as u32));
                }
            }
            unit += ch.len_utf16() as u32;
        }
    }
    out
}

fn expand(quads: &[u32]) -> Vec<(u32, u32, u32)> {
    quads.chunks(4).flat_map(|q| (q[1]..q[1] + q[2]).map(move |u| (q[0], u, q[3]))).collect()
}

#[test]
fn visible_lines_utf16_match_reference_with_multibyte_text_and_pending_edits() {
    let language = LanguageId::Rust;
    let mut text = String::new();
    for i in 0..400 {
        text.push_str(&format!(
            "fn função_{i}() -> &'static str {{ \"olá 😀 漢字 {i}\" }} // comentário é 🎉\n"
        ));
    }
    let mut document = Document::new(&text);
    let lines = 100..160;
    let view = document.byte_of_line(lines.start)..document.byte_of_line(lines.end);
    let mut client = open(language, HighlightBudget::default(), &document, view.clone());
    let mut scratch = Utf16Scratch::default();
    let mut quads = Vec::new();

    let check = |client: &SyntaxClient, document: &Document, scratch: &mut Utf16Scratch, quads: &mut Vec<u32>| {
        let snapshot = document.snapshot();
        client.view.visible_lines_utf16(&snapshot, lines.clone(), scratch, quads);
        let bytes = snapshot.line_range(lines.start).start..snapshot.line_range(lines.end - 1).end;
        let mut shown = Vec::new();
        client.view.viewport_spans(&bytes, &mut shown);
        assert_eq!(expand(quads), reference_utf16(&snapshot, &shown, lines.clone()));
        assert!(!quads.is_empty());
    };
    check(&client, &document, &mut scratch, &mut quads);

    // Edições pendentes (sem esperar o worker): os estilos deslocados também
    // são convertidos corretamente.
    for k in 0..5 {
        let at = document.byte_of_line(lines.start + 3 + k) + 3;
        let edit = document.replace(at..at, "ç😀");
        client.did_edit(document.snapshot(), edit, view.clone());
        check(&client, &document, &mut scratch, &mut quads);
    }
    client.wait_for(document.revision(), WAIT).unwrap();
    check(&client, &document, &mut scratch, &mut quads);
}
