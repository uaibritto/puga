//! Referência sem fronteira: o mesmo trabalho do núcleo medido só no Rust.
//! A diferença entre isto e os números do Swift é o custo da fronteira mais
//! o consumo no Swift.

use std::hint::black_box;

use poc_ffi_core::{EditorDocument, generate_source_text, monotonic_nanoseconds};

fn report(scenario: &str, mut samples: Vec<u64>) {
    samples.sort_unstable();
    let percentile = |fraction: f64| samples[((samples.len() - 1) as f64 * fraction).round() as usize] as f64 / 1_000.0;
    println!(
        "| Rust puro (sem fronteira) | {scenario} | {:.1} µs | {:.1} µs | {:.1} µs | {} |",
        percentile(0.5),
        percentile(0.99),
        *samples.last().unwrap() as f64 / 1_000.0,
        samples.len()
    );
}

fn main() {
    let text = generate_source_text(10 * 1024 * 1024);
    let mut document = EditorDocument::new(&text);
    let line_count = document.line_count();
    // Início da linha do meio, calculado pelo texto original.
    let middle = text.as_bytes()[..text.len() / 2].iter().rposition(|&byte| byte == b'\n').unwrap();
    let mut cursor = middle + 1;

    let mut samples = Vec::with_capacity(2_000);
    for _ in 0..2_000 {
        let start = monotonic_nanoseconds();
        document.insert(cursor, "b").unwrap();
        black_box(document.viewport(line_count / 2 - 30, 60));
        samples.push(monotonic_nanoseconds() - start);
        cursor += 1;
    }
    report("tecla: inserir + viewport 60 linhas", samples);

    let mut samples = Vec::with_capacity(2_000);
    for index in 0..2_000 {
        let start = monotonic_nanoseconds();
        black_box(document.viewport((index * 37) % (line_count - 150), 150));
        samples.push(monotonic_nanoseconds() - start);
    }
    report("viewport 150 linhas", samples);
}
