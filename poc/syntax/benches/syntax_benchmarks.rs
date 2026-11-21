//! Benchmarks da PoC-4.
//!
//! Harness próprio, sem criterion: cada operação é cronometrada individualmente
//! para reportar p50/p99/máximo (o que importa num editor é o pior quadro).
//! A saída é Markdown, colada em `docs/benchmarks/poc-4-syntax-raw-results.md`.
//!
//! Uso: `cargo bench`                         (tudo; documento grande de 100 MiB)
//!      `ORKA_BENCH_LARGE_MIB=10 cargo bench` (documento grande menor)
//!      `ORKA_BENCH_ONLY=latencia cargo bench` (só as seções cujo nome contém o texto)

use std::ffi::c_void;
use std::ops::Range;
use std::sync::atomic::{AtomicIsize, Ordering};
use std::time::{Duration, Instant};

use poc_syntax::generator::{generate_document, generate_long_line_document, template};
use poc_syntax::language::{LanguageId, config};
use poc_syntax::styles::{pack_utf8, pack_utf16};
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::Document;
use poc_syntax::worker::{CancelPolicy, QosClass, SyntaxClient, set_current_thread_qos};

// ---------------------------------------------------------------------------
// Memória do Tree-sitter: alocador C que contabiliza os bytes vivos. O núcleo do
// Tree-sitter é C e não passa pelo alocador global do Rust.

unsafe extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn calloc(count: usize, size: usize) -> *mut c_void;
    fn realloc(pointer: *mut c_void, size: usize) -> *mut c_void;
    fn free(pointer: *mut c_void);
    fn malloc_size(pointer: *const c_void) -> usize;
}

static TS_LIVE_BYTES: AtomicIsize = AtomicIsize::new(0);

unsafe extern "C" fn counting_malloc(size: usize) -> *mut c_void {
    // SAFETY: repassa ao malloc do sistema; `malloc_size` aceita qualquer ponteiro dele.
    unsafe {
        let pointer = malloc(size);
        TS_LIVE_BYTES.fetch_add(malloc_size(pointer) as isize, Ordering::Relaxed);
        pointer
    }
}

unsafe extern "C" fn counting_calloc(count: usize, size: usize) -> *mut c_void {
    // SAFETY: idem.
    unsafe {
        let pointer = calloc(count, size);
        TS_LIVE_BYTES.fetch_add(malloc_size(pointer) as isize, Ordering::Relaxed);
        pointer
    }
}

unsafe extern "C" fn counting_realloc(pointer: *mut c_void, size: usize) -> *mut c_void {
    // SAFETY: idem; `malloc_size(NULL)` devolve 0.
    unsafe {
        let old = if pointer.is_null() { 0 } else { malloc_size(pointer) };
        let new_pointer = realloc(pointer, size);
        TS_LIVE_BYTES.fetch_add(malloc_size(new_pointer) as isize - old as isize, Ordering::Relaxed);
        new_pointer
    }
}

unsafe extern "C" fn counting_free(pointer: *mut c_void) {
    // SAFETY: idem.
    unsafe {
        if !pointer.is_null() {
            TS_LIVE_BYTES.fetch_sub(malloc_size(pointer) as isize, Ordering::Relaxed);
        }
        free(pointer);
    }
}

fn tree_sitter_live_bytes() -> isize {
    TS_LIVE_BYTES.load(Ordering::Relaxed)
}

// ---------------------------------------------------------------------------
// Estatística.

const TIME_BUDGET_PER_SCENARIO: Duration = Duration::from_secs(6);

struct Samples {
    durations: Vec<Duration>,
}

impl Samples {
    fn new() -> Self {
        Self { durations: Vec::new() }
    }

    fn push(&mut self, duration: Duration) {
        self.durations.push(duration);
    }

    fn percentile(sorted: &[Duration], fraction: f64) -> Duration {
        let index = ((sorted.len() as f64 - 1.0) * fraction).round() as usize;
        sorted[index]
    }

    fn row(mut self, language: &str, size: &str, scenario: &str) {
        if self.durations.is_empty() {
            println!("| {language} | {size} | {scenario} | — | — | — | — | 0 |");
            return;
        }
        self.durations.sort();
        let p50 = Self::percentile(&self.durations, 0.50);
        let p95 = Self::percentile(&self.durations, 0.95);
        let p99 = Self::percentile(&self.durations, 0.99);
        let max = *self.durations.last().unwrap();
        println!(
            "| {language} | {size} | {scenario} | {} | {} | {} | {} | {} |",
            format_duration(p50),
            format_duration(p95),
            format_duration(p99),
            format_duration(max),
            self.durations.len()
        );
    }
}

fn format_duration(duration: Duration) -> String {
    let nanoseconds = duration.as_nanos();
    if nanoseconds < 1_000 {
        format!("{nanoseconds} ns")
    } else if nanoseconds < 1_000_000 {
        format!("{:.1} µs", nanoseconds as f64 / 1_000.0)
    } else {
        format!("{:.2} ms", nanoseconds as f64 / 1_000_000.0)
    }
}

fn table_header(title: &str) {
    println!("\n### {title}\n");
    println!("| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |");
    println!("| --- | --- | --- | --- | --- | --- | --- | --- |");
}

fn mib(bytes: usize) -> String {
    format!("{:.0} MiB", bytes as f64 / (1024.0 * 1024.0))
}

// ---------------------------------------------------------------------------
// Documentos.

struct Case {
    language: LanguageId,
    label: String,
    text: String,
    /// Onde fica o cursor (meio do documento, dentro do viewport).
    cursor: usize,
    /// Onde colar um bloco: começo de um bloco do modelo (nível superior).
    paste_at: usize,
}

fn floor_boundary(text: &str, mut byte: usize) -> usize {
    while !text.is_char_boundary(byte) {
        byte -= 1;
    }
    byte
}

fn case(language: LanguageId, bytes: usize) -> Case {
    let text = generate_document(language, bytes);
    // Cursor no começo de uma linha no meio do documento, depois da indentação.
    let middle = floor_boundary(&text, text.len() / 2);
    let line_start = text[..middle].rfind('\n').map_or(0, |i| i + 1);
    let indent = text[line_start..].bytes().take_while(|b| *b == b' ').count();
    let header: String = template(language).chars().take(8).collect();
    let paste_at = text[..middle].rfind(&header).unwrap_or(0);
    Case { language, label: mib(text.len()), cursor: line_start + indent, paste_at, text }
}

fn long_line_case(chars: usize) -> Case {
    let (text, line) = generate_long_line_document(chars);
    let cursor = floor_boundary(&text, line.start + line.len() / 2);
    Case {
        language: LanguageId::TypeScript,
        label: "linha de 100 mil caracteres".into(),
        paste_at: line.end + 1,
        text,
        cursor,
    }
}

/// Viewport: ~60 linhas em volta do cursor; numa linha longa, uma janela de
/// 8 KiB em volta do cursor (o que caberia na tela com rolagem horizontal).
fn viewport_around(document: &Document, text_len: usize, cursor: usize, long_line: bool) -> Range<usize> {
    if long_line {
        return cursor.saturating_sub(4096)..(cursor + 4096).min(text_len);
    }
    let snapshot = document.snapshot();
    let mut line = 0;
    // Busca binária pela linha do cursor via byte_of_line.
    let (mut low, mut high) = (0, document.line_len());
    while low < high {
        let mid = (low + high) / 2;
        if snapshot.byte_of_line(mid) <= cursor {
            line = mid;
            low = mid + 1;
        } else {
            high = mid;
        }
    }
    let first = line.saturating_sub(20);
    document.byte_of_line(first)..document.byte_of_line(first + 60)
}

// ---------------------------------------------------------------------------
// Seções.

/// Pressão de memória do macOS, swap e RSS deste processo, impressos no início
/// de cada seção (contexto para interpretar as medições).
fn memory_state(label: &str) {
    let sysctl = |name: &str| {
        std::process::Command::new("sysctl")
            .args(["-n", name])
            .output()
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
            .unwrap_or_default()
    };
    let rss_kib: u64 = std::process::Command::new("ps")
        .args(["-o", "rss=", "-p", &std::process::id().to_string()])
        .output()
        .ok()
        .and_then(|o| String::from_utf8_lossy(&o.stdout).trim().parse().ok())
        .unwrap_or(0);
    let level = match sysctl("kern.memorystatus_vm_pressure_level").as_str() {
        "1" => "1 (normal)".to_owned(),
        "2" => "2 (aviso)".to_owned(),
        "4" => "4 (crítica)".to_owned(),
        other => other.to_owned(),
    };
    println!(
        "\n> Memória — {label}: pressão {level}; swap {}; RSS do processo {:.0} MiB; árvores Tree-sitter vivas {:.0} MiB",
        sysctl("vm.swapusage"),
        rss_kib as f64 / 1024.0,
        tree_sitter_live_bytes() as f64 / (1024.0 * 1024.0)
    );
}

fn section_enabled(name: &str) -> bool {
    match std::env::var("ORKA_BENCH_ONLY") {
        Ok(filter) => filter.split(',').any(|f| name.contains(f.trim())),
        Err(_) => true,
    }
}

fn bench_query_compilation() {
    println!("\n### Compilação das consultas de destaque (uma vez por processo)\n");
    println!("| Linguagem | Tempo | Padrões | Capturas mapeadas / total |");
    println!("| --- | --- | --- | --- |");
    for id in [
        LanguageId::Rust,
        LanguageId::TypeScript,
        LanguageId::Markdown,
        LanguageId::MarkdownInline,
        LanguageId::Swift,
    ] {
        let start = Instant::now();
        let language = config(id);
        let elapsed = start.elapsed();
        let mapped = language.capture_styles.iter().filter(|s| s.is_some()).count();
        println!(
            "| {} | {} | {} | {mapped} / {} |",
            id.name(),
            format_duration(elapsed),
            language.highlights.pattern_count(),
            language.capture_styles.len()
        );
    }
}

/// C4.4 — parse inicial: tempo e memória da árvore.
fn bench_initial_parse(cases: &[&Case]) {
    println!("\n### C4.4 — Parse inicial (tempo e memória da árvore)\n");
    println!(
        "| Linguagem | Documento | p50 | p95 | p99 | máx | amostras | memória da árvore | × o texto | trechos injetados |"
    );
    println!("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |");
    for case in cases {
        let document = Document::new(&case.text);
        let snapshot = document.snapshot();
        let mut samples = Samples::new();
        let mut memory = 0isize;
        let mut injections = 0;
        let start_all = Instant::now();
        let runs = if case.text.len() > 16 * 1024 * 1024 { 1 } else { 5 };
        for _ in 0..runs {
            let before = tree_sitter_live_bytes();
            let mut state = SyntaxState::new(case.language);
            let start = Instant::now();
            let stats = state.parse(&snapshot);
            samples.push(start.elapsed());
            memory = tree_sitter_live_bytes() - before;
            injections = stats.injection_layers;
            drop(state);
            if start_all.elapsed() > TIME_BUDGET_PER_SCENARIO {
                break;
            }
        }
        let mut sorted = samples.durations.clone();
        sorted.sort();
        println!(
            "| {} | {} | {} | {} | {} | {} | {} | {:.1} MiB | {:.1}× | {} |",
            case.language.name(),
            case.label,
            format_duration(Samples::percentile(&sorted, 0.5)),
            format_duration(Samples::percentile(&sorted, 0.95)),
            format_duration(Samples::percentile(&sorted, 0.99)),
            format_duration(*sorted.last().unwrap()),
            sorted.len(),
            memory as f64 / (1024.0 * 1024.0),
            memory as f64 / case.text.len() as f64,
            injections
        );
    }
}

/// Um tipo de edição medido em sequência.
#[derive(Clone, Copy)]
enum EditKind {
    /// Digitar uma linha de código caractere a caractere no cursor, sem ajuda
    /// do editor (abrir `"` deixa a string aberta até a próxima aspa).
    Typing,
    /// A mesma linha com fechamento automático de pares: abrir `"`, `(`, `[`, `{`
    /// insere o par; digitar o fechamento só move o cursor (sem edição).
    TypingAutoPair,
    /// Apagar caracteres antes do cursor (backspace sobre código existente).
    Backspace,
    /// Colar um bloco balanceado de ~10 linhas no nível superior e desfazer.
    PasteAndUndo,
}

const TYPED_LINE: &str = "let valor_atual = calcular(indice, \"texto\");\n";

/// Operações de digitação com pares automáticos: `Some(texto)` insere `texto`
/// e avança o cursor 1 caractere; `None` só pula o fechamento já inserido.
fn auto_pair_operations(line: &str) -> Vec<Option<String>> {
    let mut expected: Vec<char> = Vec::new();
    let mut operations = Vec::new();
    for character in line.chars() {
        if expected.last() == Some(&character) {
            expected.pop();
            operations.push(None);
            continue;
        }
        let closer = match character {
            '"' => Some('"'),
            '(' => Some(')'),
            '[' => Some(']'),
            '{' => Some('}'),
            _ => None,
        };
        match closer {
            Some(closer) => {
                expected.push(closer);
                operations.push(Some(format!("{character}{closer}")));
            }
            None => operations.push(Some(character.to_string())),
        }
    }
    operations
}

/// Bloco balanceado (função completa) para colar no nível superior.
fn paste_block(language: LanguageId) -> &'static str {
    match language {
        LanguageId::Rust => "fn auxiliar_999(entrada: &[u32]) -> u64 {\n    let mut soma = 0u64;\n    for valor in entrada {\n        if *valor % 2 == 0 {\n            soma += u64::from(*valor);\n        }\n    }\n    // comentário: “ação”\n    soma\n}\n\n",
        LanguageId::TypeScript => "export function auxiliar999(entrada: number[]): number {\n  let soma = 0;\n  for (const valor of entrada) {\n    if (valor % 2 === 0) {\n      soma += valor;\n    }\n  }\n  // comentário: “ação”\n  return soma;\n}\n\n",
        LanguageId::Swift => "func auxiliar999(_ entrada: [Int]) -> Int {\n    var soma = 0\n    for valor in entrada {\n        if valor % 2 == 0 {\n            soma += valor\n        }\n    }\n    // comentário: “ação”\n    return soma\n}\n\n",
        LanguageId::Markdown | LanguageId::MarkdownInline => "## Seção colada 999\n\nParágrafo com **negrito** e `código`.\n\n```rust\nfn colado() -> u32 { 42 }\n```\n\n- item colado\n\n",
    }
}

struct LatencySamples {
    main_thread: Samples,
    edit_to_styles: Samples,
    parse: Samples,
    injections: Samples,
    highlight: Samples,
}

/// C4.1, C4.2, C4.3 — edição sequencial: cada edição espera o resultado antes da
/// próxima (latência sem fila). Mede o custo na thread principal (editar a
/// rope + snapshot + enviar) e o tempo da edição até os estilos novos chegarem.
fn measure_edits(case: &Case, kind: EditKind, max_samples: usize) -> LatencySamples {
    let long_line = case.label.contains("linha");
    let mut document = Document::new(&case.text);
    let mut cursor = case.cursor;
    let viewport = viewport_around(&document, case.text.len(), cursor, long_line);
    let mut viewport = viewport;
    let mut client = SyntaxClient::open(case.language, document.snapshot(), viewport.clone());
    client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
    let mut samples = LatencySamples {
        main_thread: Samples::new(),
        edit_to_styles: Samples::new(),
        parse: Samples::new(),
        injections: Samples::new(),
        highlight: Samples::new(),
    };
    let block = paste_block(case.language);
    let typed: Vec<&str> = TYPED_LINE.split_inclusive(|_| true).collect();
    let auto_pair = auto_pair_operations(TYPED_LINE);
    let started = Instant::now();
    let mut step = 0usize;
    let mut operation = 0usize;
    while samples.edit_to_styles.durations.len() < max_samples
        && started.elapsed() < TIME_BUDGET_PER_SCENARIO
    {
        let (range, inserted): (Range<usize>, &str) = match kind {
            EditKind::Typing => (cursor..cursor, typed[step % typed.len()]),
            EditKind::TypingAutoPair => {
                let next = &auto_pair[operation % auto_pair.len()];
                operation += 1;
                match next {
                    Some(text) => (cursor..cursor, text.as_str()),
                    None => {
                        cursor += 1; // pula o fechamento: sem edição
                        continue;
                    }
                }
            }
            EditKind::Backspace => {
                let mut start = cursor - 1;
                while !document.is_char_boundary(start) {
                    start -= 1;
                }
                (start..cursor, "")
            }
            EditKind::PasteAndUndo => {
                if step.is_multiple_of(2) {
                    (case.paste_at..case.paste_at, block)
                } else {
                    (case.paste_at..case.paste_at + block.len(), "")
                }
            }
        };
        let t0 = Instant::now();
        let edit = document.replace(range, inserted);
        let snapshot = document.snapshot();
        let delta = edit.new_end_byte as isize - edit.old_end_byte as isize;
        viewport.end = (viewport.end as isize + delta) as usize;
        client.did_edit(snapshot, edit, viewport.clone());
        samples.main_thread.push(t0.elapsed());
        let revision = document.revision();
        client.wait_for(revision, Duration::from_secs(600)).expect("resultado");
        samples.edit_to_styles.push(t0.elapsed());
        let timing = client.displayed().unwrap().timing;
        samples.parse.push(timing.parse_host);
        samples.injections.push(timing.parse_injections);
        samples.highlight.push(timing.highlight);
        match kind {
            EditKind::Typing => cursor = edit.new_end_byte,
            EditKind::TypingAutoPair => {
                // Avança só o caractere digitado (o fechamento fica à frente).
                let first = inserted.chars().next().map_or(0, char::len_utf8);
                cursor = edit.start_byte + first;
            }
            EditKind::Backspace => cursor = edit.start_byte,
            EditKind::PasteAndUndo => {}
        }
        step += 1;
    }
    drop(client);
    samples
}

fn bench_edit_latency(cases: &[&Case]) {
    table_header("C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos");
    for case in cases {
        let max = if case.text.len() > 16 * 1024 * 1024 { 150 } else { 400 };
        for (kind, name) in [
            (EditKind::TypingAutoPair, "digitar com pares automáticos"),
            (EditKind::Typing, "digitar sem pares automáticos"),
            (EditKind::Backspace, "apagar (backspace)"),
            (EditKind::PasteAndUndo, "colar 10 linhas / desfazer"),
        ] {
            let samples = measure_edits(case, kind, max);
            let language = case.language.name();
            samples.main_thread.row(language, &case.label, &format!("{name}: thread principal (C4.1)"));
            samples
                .edit_to_styles
                .row(language, &case.label, &format!("{name}: edição → estilos (C4.2/C4.3)"));
            samples.parse.row(language, &case.label, &format!("{name}: └ reparse incremental"));
            if case.language == LanguageId::Markdown {
                samples.injections.row(language, &case.label, &format!("{name}: └ injeções"));
            }
            samples.highlight.row(language, &case.label, &format!("{name}: └ consulta do viewport"));
        }
    }
}

/// Edições que invalidam boa parte do documento (pior caso, não "típicas").
fn bench_worst_case_edits(cases: &[&Case]) {
    table_header("Pior caso — edições que mudam a interpretação do resto do documento");
    for case in cases {
        let fragments: &[(&str, &str)] = match case.language {
            LanguageId::Rust | LanguageId::TypeScript | LanguageId::Swift => {
                &[("abrir comentário de bloco `/*`", "/*"), ("abrir string `\"`", "\"")]
            }
            _ => &[("abrir bloco de código ```", "```\n"), ("abrir comentário HTML", "<!--")],
        };
        for (name, fragment) in fragments {
            let mut document = Document::new(&case.text);
            let position = document.byte_of_line(2);
            let viewport = document.byte_of_line(0)..document.byte_of_line(60);
            let mut client =
                SyntaxClient::open(case.language, document.snapshot(), viewport.clone());
            client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
            let mut insert = Samples::new();
            let mut undo = Samples::new();
            let runs = if case.text.len() > 16 * 1024 * 1024 { 2 } else { 10 };
            for _ in 0..runs {
                let t0 = Instant::now();
                let edit = document.replace(position..position, fragment);
                client.did_edit(document.snapshot(), edit, viewport.clone());
                client.wait_for(document.revision(), Duration::from_secs(600)).expect("resultado");
                insert.push(t0.elapsed());
                let t0 = Instant::now();
                let edit = document.replace(position..position + fragment.len(), "");
                client.did_edit(document.snapshot(), edit, viewport.clone());
                client.wait_for(document.revision(), Duration::from_secs(600)).expect("resultado");
                undo.push(t0.elapsed());
            }
            let language = case.language.name();
            insert.row(language, &case.label, &format!("{name} no início: edição → estilos"));
            undo.row(language, &case.label, &format!("{name}: desfazer → estilos"));
        }
    }
}

/// Digitação contínua num ritmo fixo, comparando políticas de cancelamento.
/// Mede, para cada edição, quanto tempo a tela fica com estilos só deslocados
/// até chegar um resultado que a inclua.
fn bench_typing_cadence(case: &Case, interval: Duration, edits: usize) {
    for (policy_name, policy) in
        [("cancelar sempre", CancelPolicy::ALWAYS), ("anti-inanição (padrão)", CancelPolicy::ANTI_STARVATION)]
    {
        let mut document = Document::new(&case.text);
        let mut cursor = case.cursor;
        let mut viewport = viewport_around(&document, case.text.len(), cursor, false);
        let mut client =
            SyntaxClient::open_with(case.language, policy, document.snapshot(), viewport.clone());
        client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
        let typed: Vec<&str> = TYPED_LINE.split_inclusive(|_| true).collect();
        let mut edit_times: Vec<Instant> = Vec::with_capacity(edits);
        let mut covered = 0usize; // edições já cobertas por um resultado
        let mut coverage = Samples::new();
        let mut main_thread = Samples::new();
        let mut frame = Vec::new();
        let mut frame_cost = Samples::new();
        let start = Instant::now();
        for index in 0..edits {
            let due = start + interval * index as u32;
            // Entre teclas, a thread principal "desenha quadros" a ~120 Hz.
            loop {
                if client.poll() {
                    let revision = client.view.displayed_revision().unwrap() as usize;
                    let now = Instant::now();
                    while covered < revision.min(edit_times.len()) {
                        coverage.push(now - edit_times[covered]);
                        covered += 1;
                    }
                }
                let t = Instant::now();
                client.view.viewport_spans(&viewport, &mut frame);
                frame_cost.push(t.elapsed());
                let now = Instant::now();
                if now >= due {
                    break;
                }
                std::thread::sleep((due - now).min(Duration::from_micros(8333)));
            }
            let t0 = Instant::now();
            let edit = document.replace(cursor..cursor, typed[index % typed.len()]);
            cursor = edit.new_end_byte;
            viewport.end += edit.new_end_byte - edit.start_byte;
            client.did_edit(document.snapshot(), edit, viewport.clone());
            main_thread.push(t0.elapsed());
            edit_times.push(t0);
        }
        client.wait_for(document.revision(), Duration::from_secs(600)).expect("final");
        let now = Instant::now();
        while covered < edit_times.len() {
            coverage.push(now - edit_times[covered]);
            covered += 1;
        }
        let stats = client.worker.shutdown();
        let language = case.language.name();
        let label = format!("{} (1 tecla a cada {} ms)", case.label, interval.as_millis());
        coverage.row(
            language,
            &label,
            &format!(
                "{policy_name}: tecla → estilos que a incluem ({} resultados, {} cancelados)",
                stats.results, stats.cancelled_parses
            ),
        );
        main_thread.row(language, &label, &format!("{policy_name}: thread principal por tecla (C4.1)"));
        frame_cost.row(
            language,
            &label,
            &format!("{policy_name}: spans do quadro (deslocar + recortar)"),
        );
    }
}

/// Rolagem: só a consulta do viewport, sem reparse.
fn bench_scroll(cases: &[&Case]) {
    table_header("Rolagem — nova consulta de viewport, sem reparse");
    for case in cases {
        let document = Document::new(&case.text);
        let viewport = document.byte_of_line(0)..document.byte_of_line(60);
        let mut client = SyntaxClient::open(case.language, document.snapshot(), viewport);
        client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
        let mut latency = Samples::new();
        let mut highlight = Samples::new();
        let lines = document.line_len();
        let long_line = case.label.contains("linha");
        let started = Instant::now();
        let mut revision_marker = 0;
        for index in 0..200 {
            if started.elapsed() > TIME_BUDGET_PER_SCENARIO {
                break;
            }
            let viewport = if long_line {
                // Rolagem horizontal: janelas de 8 KiB ao longo da linha longa.
                let start = floor_boundary(&case.text, (index * 7919 * 13) % (case.text.len() - 8192));
                start..floor_boundary(&case.text, start + 8192)
            } else {
                let first = (index * 7919) % lines.saturating_sub(61).max(1);
                document.byte_of_line(first)..document.byte_of_line(first + 60)
            };
            let t0 = Instant::now();
            client.did_scroll(document.snapshot(), viewport.clone());
            // Rolagem não muda a revisão: espera o resultado do viewport pedido.
            loop {
                let result = client.worker.recv_timeout(Duration::from_secs(60)).expect("resultado");
                if result.viewport == viewport {
                    latency.push(t0.elapsed());
                    highlight.push(result.timing.highlight);
                    break;
                }
            }
            revision_marker += 1;
        }
        let _ = revision_marker;
        let scenario = if long_line { "rolar na horizontal → estilos da nova janela" } else { "rolar → estilos do novo viewport" };
        latency.row(case.language.name(), &case.label, scenario);
        highlight.row(case.language.name(), &case.label, "└ consulta do viewport");
    }
}

/// Formato dos spans: tamanho empacotado e custo da conversão para UTF-16.
fn bench_packing(cases: &[&Case]) {
    println!("\n### Formato dos spans para a fronteira (viewport de 60 linhas)\n");
    println!(
        "| Linguagem | Documento | spans | bytes do viewport | empacotado | UTF-8: empacotar p50 | UTF-16: empacotar p50 | UTF-16: p99 |"
    );
    println!("| --- | --- | --- | --- | --- | --- | --- | --- |");
    for case in cases {
        let long_line = case.label.contains("linha");
        let document = Document::new(&case.text);
        let snapshot = document.snapshot();
        let viewport = viewport_around(&document, case.text.len(), case.cursor, long_line);
        let mut state = SyntaxState::new(case.language);
        state.parse(&snapshot);
        let spans = state.highlight(&snapshot, viewport.clone());
        let text = snapshot.slice_to_string(viewport.clone());
        let mut utf8 = Samples::new();
        let mut utf16 = Samples::new();
        for _ in 0..500 {
            let t = Instant::now();
            std::hint::black_box(pack_utf8(1, viewport.start, &spans));
            utf8.push(t.elapsed());
            let t = Instant::now();
            std::hint::black_box(pack_utf16(1, viewport.start, &text, &spans));
            utf16.push(t.elapsed());
        }
        let packed = pack_utf8(1, viewport.start, &spans);
        utf8.durations.sort();
        utf16.durations.sort();
        println!(
            "| {} | {} | {} | {} | {} bytes | {} | {} | {} |",
            case.language.name(),
            case.label,
            spans.len(),
            viewport.len(),
            packed.byte_size(),
            format_duration(Samples::percentile(&utf8.durations, 0.5)),
            format_duration(Samples::percentile(&utf16.durations, 0.5)),
            format_duration(Samples::percentile(&utf16.durations, 0.99)),
        );
    }
}

fn main() {
    // SAFETY: chamado antes de qualquer outra chamada ao Tree-sitter; as quatro
    // funções são da mesma família (malloc do sistema).
    unsafe {
        tree_sitter::set_allocator(Some(tree_sitter::Allocator {
            malloc: counting_malloc,
            calloc: counting_calloc,
            realloc: counting_realloc,
            free: counting_free,
        }));
    }
    // A thread principal de um app AppKit roda com QoS "user interactive".
    set_current_thread_qos(QosClass::UserInteractive);
    let large_mib: usize =
        std::env::var("ORKA_BENCH_LARGE_MIB").ok().and_then(|v| v.parse().ok()).unwrap_or(100);
    println!("# PoC-4 — resultados brutos do harness\n");
    println!(
        "Documento grande: {large_mib} MiB (Rust). Orçamento de tempo por cenário: {} s.",
        TIME_BUDGET_PER_SCENARIO.as_secs()
    );

    if section_enabled("consultas") {
        memory_state("início da seção consultas");
        bench_query_compilation();
    }

    let one_mib: Vec<Case> =
        LanguageId::ALL_HOSTS.iter().map(|&language| case(language, 1024 * 1024)).collect();
    let long_line = long_line_case(100_000);
    let small: Vec<&Case> = one_mib.iter().chain(std::iter::once(&long_line)).collect();

    if section_enabled("parse") {
        memory_state("início da seção parse");
        bench_initial_parse(&small);
    }
    if section_enabled("latencia") {
        memory_state("início da seção latencia");
        bench_edit_latency(&small);
    }
    if section_enabled("piorcaso") {
        memory_state("início da seção piorcaso");
        bench_worst_case_edits(&one_mib.iter().collect::<Vec<_>>());
    }
    if section_enabled("rolagem") {
        memory_state("início da seção rolagem");
        bench_scroll(&small);
    }
    if section_enabled("formato") {
        memory_state("início da seção formato");
        bench_packing(&small);
    }
    if section_enabled("ritmo") {
        memory_state("início da seção ritmo");
        table_header("Digitação contínua em ritmo fixo — políticas de cancelamento");
        bench_typing_cadence(&one_mib[0], Duration::from_millis(2), 1000);
        bench_typing_cadence(&one_mib[0], Duration::from_millis(30), 200);
    }

    if section_enabled("grande") {
        memory_state("início da seção grande");
        let large = case(LanguageId::Rust, large_mib * 1024 * 1024);
        bench_initial_parse(&[&large]);
        bench_edit_latency(&[&large]);
        bench_worst_case_edits(&[&large]);
        bench_scroll(&[&large]);
        table_header("Digitação contínua em ritmo fixo — documento grande");
        bench_typing_cadence(&large, Duration::from_millis(30), 150);
    }
    memory_state("fim");
}
