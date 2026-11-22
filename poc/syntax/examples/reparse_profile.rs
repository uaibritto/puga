//! Investigação (descartável): o reparse incremental cresce com o documento?
//! Compara a leitura em pedaços da rope com um `&str` contíguo e conta leituras.
use std::time::Instant;
use poc_syntax::generator::generate_document;
use poc_syntax::language::{LanguageId, config};
use poc_syntax::text::Document;
use tree_sitter::Parser;

fn main() {
    let mib: usize = std::env::args().nth(1).and_then(|v| v.parse().ok()).unwrap_or(10);
    let language = match std::env::args().nth(2).as_deref() { Some("ts") => LanguageId::TypeScript, Some("swift") => LanguageId::Swift, _ => LanguageId::Rust };
    let mut text = generate_document(language, mib << 20);
    let mut document = Document::new(&text);
    let mut parser = Parser::new();
    parser.set_language(&config(language).language).unwrap();
    let mut tree_rope = { let s = document.snapshot(); let mut r = s.reader(); parser.parse_with_options(&mut |o, _| r.read(o), None, None).unwrap() };
    let mut tree_str = parser.parse(&text, None).unwrap();
    let mut middle = text.len() / 2; while !text.is_char_boundary(middle) { middle -= 1; }
    let line = text[..middle].rfind('\n').unwrap() + 1;
    let (mut rope_total, mut str_total, mut reads_total, mut bytes_total) = (0u128, 0u128, 0usize, 0usize);
    let n: usize = std::env::var("N").ok().and_then(|v| v.parse().ok()).unwrap_or(20);
    for i in 0..n {
        let pos = line + i;
        let edit = document.replace(pos..pos, "x");
        text.insert(pos, 'x');
        tree_rope.edit(&edit);
        tree_str.edit(&edit);
        let s = document.snapshot();
        let mut r = s.reader();
        let (mut reads, mut bytes) = (0usize, 0usize);
        let t = Instant::now();
        tree_rope = parser.parse_with_options(&mut |o, _| { reads += 1; let c = r.read(o); bytes += c.len(); c }, Some(&tree_rope), None).unwrap();
        rope_total += t.elapsed().as_micros();
        let t = Instant::now();
        tree_str = parser.parse(&text, Some(&tree_str)).unwrap();
        str_total += t.elapsed().as_micros();
        reads_total += reads; bytes_total += bytes;
    }
    let root = tree_str.root_node();
    println!("{mib} MiB {}: reparse rope {} µs, &str {} µs (média de {n}); leituras por reparse {}, bytes entregues {}; filhos da raiz {}",
        language.name(), rope_total / n as u128, str_total / n as u128, reads_total / n, bytes_total / n, root.child_count());
}
