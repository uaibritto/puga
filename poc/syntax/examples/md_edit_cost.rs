//! Investigação (descartável): custo de `SyntaxState::edit` com muitas injeções.
use std::time::Instant;
use poc_syntax::generator::generate_document;
use poc_syntax::language::LanguageId;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::Document;
fn main() {
    let text = generate_document(LanguageId::Markdown, 1 << 20);
    let mut document = Document::new(&text);
    let mut state = SyntaxState::new(LanguageId::Markdown);
    state.parse(&document.snapshot());
    let mut pos = text.len() / 2; while !text.is_char_boundary(pos) { pos -= 1; }
    let (mut edit_total, mut parse_total) = (0u128, 0u128);
    for _ in 0..50 {
        let edit = document.replace(pos..pos, "a"); pos += 1;
        let t = Instant::now(); state.edit(&edit); edit_total += t.elapsed().as_micros();
        let t = Instant::now(); let st = state.parse(&document.snapshot()); parse_total += t.elapsed().as_micros(); if std::env::var_os("V").is_some() { println!("{:?}", st); }
    }
    println!("{} trechos: edit {} µs, parse {} µs (média)", state.injection_layer_count(), edit_total / 50, parse_total / 50);
}
