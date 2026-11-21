//! Benchmarks da PoC-3.
//!
//! Harness próprio, sem criterion: cada cenário roda sobre um buffer novo e
//! cada operação é cronometrada individualmente, para reportar p50/p99/máximo.
//! O que interessa para um editor é a latência do pior quadro, não a média.
//!
//! Uso: `cargo bench` (tamanhos padrão 1 MiB e 100 MiB)
//!      `ORKA_BENCH_SIZES_MIB=1,10 cargo bench`

use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use poc_buffer::TextBuffer;
use poc_buffer::crop_buffer::CropBuffer;
use poc_buffer::gap_buffer::GapBuffer;
use poc_buffer::piece_table::PieceTable;
use poc_buffer::ropey_buffer::RopeyBuffer;
use poc_buffer::text_generator::{DeterministicRandom, EDIT_FRAGMENTS, generate_source_text};

// ---------------------------------------------------------------------------
// Medição de memória: alocador que contabiliza os bytes vivos no heap.

struct CountingAllocator;

static LIVE_HEAP_BYTES: AtomicUsize = AtomicUsize::new(0);

unsafe impl GlobalAlloc for CountingAllocator {
    // SAFETY: delega integralmente ao alocador do sistema; só contabiliza tamanhos.
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        LIVE_HEAP_BYTES.fetch_add(layout.size(), Ordering::Relaxed);
        unsafe { System.alloc(layout) }
    }
    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        LIVE_HEAP_BYTES.fetch_sub(layout.size(), Ordering::Relaxed);
        unsafe { System.dealloc(pointer, layout) }
    }
    unsafe fn realloc(&self, pointer: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        LIVE_HEAP_BYTES.fetch_add(new_size, Ordering::Relaxed);
        LIVE_HEAP_BYTES.fetch_sub(layout.size(), Ordering::Relaxed);
        unsafe { System.realloc(pointer, layout, new_size) }
    }
}

#[global_allocator]
static GLOBAL: CountingAllocator = CountingAllocator;

fn live_heap_bytes() -> usize {
    LIVE_HEAP_BYTES.load(Ordering::Relaxed)
}

// ---------------------------------------------------------------------------
// Estatística.

/// Limite de tempo por cenário. Operações O(n) em 100 MiB são lentas; em vez de
/// esperar minutos, coletamos as amostras que couberem nesse intervalo.
const TIME_BUDGET_PER_SCENARIO: Duration = Duration::from_secs(4);

struct Samples {
    durations: Vec<Duration>,
}

impl Samples {
    fn new() -> Self {
        Self { durations: Vec::new() }
    }

    fn record<T>(&mut self, operation: impl FnOnce() -> T) -> T {
        let start = Instant::now();
        let result = operation();
        self.durations.push(start.elapsed());
        result
    }

    fn percentile(sorted: &[Duration], fraction: f64) -> Duration {
        let index = ((sorted.len() as f64 - 1.0) * fraction).round() as usize;
        sorted[index]
    }

    fn report(mut self, implementation: &str, size_label: &str, scenario: &str) {
        self.durations.sort();
        let p50 = Self::percentile(&self.durations, 0.50);
        let p99 = Self::percentile(&self.durations, 0.99);
        let max = *self.durations.last().unwrap();
        println!(
            "| {implementation} | {size_label} | {scenario} | {} | {} | {} | {} |",
            format_duration(p50),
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

// ---------------------------------------------------------------------------
// Cenários.
//
// Posições aleatórias sempre caem em inícios de linha, que são fronteiras de
// caractere garantidas, sem precisar consultar o texto.

fn random_line_start<B: TextBuffer>(buffer: &B, random: &mut DeterministicRandom) -> usize {
    buffer.byte_offset_of_line(random.below(buffer.line_count()))
}

fn apply_random_edit<B: TextBuffer>(buffer: &mut B, random: &mut DeterministicRandom) {
    let line_count = buffer.line_count();
    let line = random.below(line_count.saturating_sub(1).max(1));
    let start = buffer.byte_offset_of_line(line);
    if random.below(3) == 0 && line + 1 < line_count {
        // Apaga a linha inteira.
        let end = buffer.byte_offset_of_line(line + 1);
        buffer.delete(start..end);
    } else {
        buffer.insert(start, EDIT_FRAGMENTS[random.below(EDIT_FRAGMENTS.len())]);
    }
}

const TYPED_TEXT: &[u8] = b"let current_value = compute(index);\n";
const EDITS_PER_SCENARIO: usize = 1_000;
const CURSORS_FOR_MULTI_CURSOR: usize = 1_000;
const QUERIES_PER_SCENARIO: usize = 200;
const VIEWPORT_LINES: usize = 60;

fn run_suite<B: TextBuffer>(implementation: &str, size_label: &str, text: &str) {
    // Carga e memória.
    {
        let mut samples = Samples::new();
        let mut heap_after_load = 0;
        for _ in 0..3 {
            let heap_before = live_heap_bytes();
            let buffer = samples.record(|| B::from_text(text));
            heap_after_load = live_heap_bytes() - heap_before;
            drop(buffer);
        }
        samples.report(implementation, size_label, "carregar documento");
        println!(
            "| {implementation} | {size_label} | memória após carregar | {:.2}× o texto | | | |",
            heap_after_load as f64 / text.len() as f64
        );
    }

    // Digitação sequencial no meio do documento.
    {
        let mut buffer = B::from_text(text);
        let mut cursor = buffer.byte_offset_of_line(buffer.line_count() / 2);
        let mut samples = Samples::new();
        for index in 0..EDITS_PER_SCENARIO {
            let character = &TYPED_TEXT[index % TYPED_TEXT.len()..][..1];
            let character = std::str::from_utf8(character).unwrap();
            samples.record(|| buffer.insert(cursor, character));
            cursor += 1;
        }
        samples.report(implementation, size_label, "digitar 1 caractere");
    }

    // Digitação + snapshot. O snapshot anterior continua vivo até o próximo,
    // como aconteceria com o parser ainda trabalhando sobre ele.
    {
        let mut buffer = B::from_text(text);
        let mut cursor = buffer.byte_offset_of_line(buffer.line_count() / 2);
        let mut held_snapshot = None;
        let mut samples = Samples::new();
        let scenario_start = Instant::now();
        for index in 0..EDITS_PER_SCENARIO {
            if scenario_start.elapsed() > TIME_BUDGET_PER_SCENARIO {
                break;
            }
            let character = &TYPED_TEXT[index % TYPED_TEXT.len()..][..1];
            let character = std::str::from_utf8(character).unwrap();
            let snapshot = samples.record(|| {
                buffer.insert(cursor, character);
                buffer.snapshot()
            });
            held_snapshot = Some(snapshot);
            cursor += 1;
        }
        drop(held_snapshot);
        samples.report(implementation, size_label, "digitar 1 caractere + snapshot");
    }

    // Edições aleatórias espalhadas pelo documento.
    let mut edited_buffer = B::from_text(text);
    {
        let mut random = DeterministicRandom::new(42);
        let mut samples = Samples::new();
        let heap_before = live_heap_bytes();
        for _ in 0..EDITS_PER_SCENARIO {
            samples.record(|| apply_random_edit(&mut edited_buffer, &mut random));
        }
        let heap_growth = live_heap_bytes() as isize - heap_before as isize;
        samples.report(implementation, size_label, "edição aleatória");
        println!(
            "| {implementation} | {size_label} | memória extra após 1.000 edições | {:.2} MiB | | | |",
            heap_growth as f64 / (1024.0 * 1024.0)
        );
    }

    // Edições alternando entre 10% e 90% do documento: pior caso do gap buffer.
    {
        let mut buffer = B::from_text(text);
        let lines = buffer.line_count();
        let mut samples = Samples::new();
        let scenario_start = Instant::now();
        for index in 0..200 {
            if scenario_start.elapsed() > TIME_BUDGET_PER_SCENARIO {
                break;
            }
            let line = if index % 2 == 0 { lines / 10 } else { lines * 9 / 10 };
            let offset = buffer.byte_offset_of_line(line);
            samples.record(|| buffer.insert(offset, "x"));
        }
        samples.report(implementation, size_label, "edição alternando 10%↔90%");
    }

    // Múltiplos cursores: uma tecla inserida em 1.000 posições.
    {
        let mut buffer = B::from_text(text);
        let lines = buffer.line_count();
        let mut samples = Samples::new();
        for keystroke in 0..10 {
            // Linhas igualmente espaçadas, aplicadas de trás para frente para que
            // os offsets anteriores continuem válidos.
            let offsets: Vec<usize> = (0..CURSORS_FOR_MULTI_CURSOR)
                .map(|cursor| buffer.byte_offset_of_line(cursor * (lines - 1) / CURSORS_FOR_MULTI_CURSOR) + keystroke)
                .collect();
            samples.record(|| {
                for &offset in offsets.iter().rev() {
                    buffer.insert(offset, "x");
                }
            });
        }
        samples.report(implementation, size_label, "1 tecla com 1.000 cursores");
    }

    // Consultas sobre o buffer já editado (no piece table, com muitas peças).
    let byte_length = edited_buffer.byte_length();
    let utf16_length = edited_buffer.utf16_offset_of_byte_offset(byte_length);
    let mut random = DeterministicRandom::new(7);
    let random_offsets: Vec<usize> =
        (0..QUERIES_PER_SCENARIO).map(|_| random_line_start(&edited_buffer, &mut random)).collect();

    let query_scenarios: [(&str, &dyn Fn(usize) -> usize); 5] = [
        ("linha → byte", &|i| edited_buffer.byte_offset_of_line(edited_buffer.line_of_byte_offset(random_offsets[i]))),
        ("byte → linha", &|i| edited_buffer.line_of_byte_offset(random_offsets[i])),
        ("byte → UTF-16 (absoluto)", &|i| edited_buffer.utf16_offset_of_byte_offset(random_offsets[i])),
        ("UTF-16 → byte (absoluto)", &|i| {
            edited_buffer.byte_offset_of_utf16_offset(random_offsets[i] * utf16_length / byte_length.max(1))
        }),
        ("ler viewport de 60 linhas", &|i| {
            edited_buffer.text_of_lines(edited_buffer.line_of_byte_offset(random_offsets[i]), VIEWPORT_LINES).len()
        }),
    ];
    for (scenario, query) in query_scenarios {
        let mut samples = Samples::new();
        let scenario_start = Instant::now();
        for index in 0..QUERIES_PER_SCENARIO {
            if scenario_start.elapsed() > TIME_BUDGET_PER_SCENARIO && index >= 5 {
                break;
            }
            std::hint::black_box(samples.record(|| query(index)));
        }
        samples.report(implementation, size_label, scenario);
    }
}

fn main() {
    let sizes_in_mebibytes: Vec<usize> = std::env::var("ORKA_BENCH_SIZES_MIB")
        .unwrap_or_else(|_| "1,100".to_owned())
        .split(',')
        .map(|value| value.trim().parse().expect("tamanho inválido"))
        .collect();

    println!("| Implementação | Tamanho | Cenário | p50 | p99 | máx | amostras |");
    println!("| --- | --- | --- | --- | --- | --- | --- |");
    for size in sizes_in_mebibytes {
        let text = generate_source_text(size * 1024 * 1024, 2026);
        let size_label = format!("{size} MiB");
        run_suite::<RopeyBuffer>("ropey", &size_label, &text);
        run_suite::<CropBuffer>("crop", &size_label, &text);
        run_suite::<PieceTable>("piece table", &size_label, &text);
        run_suite::<GapBuffer>("gap buffer", &size_label, &text);
    }
}
