//! Investigação (descartável): quais teclas geram os picos de reparse?
use std::time::Instant;
use poc_syntax::generator::generate_document;
use poc_syntax::language::LanguageId;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::Document;
fn main() {
    let language = match std::env::args().nth(1).as_deref() { Some("ts") => LanguageId::TypeScript, Some("swift") => LanguageId::Swift, _ => LanguageId::Rust };
    let backspace = std::env::args().nth(2).as_deref() == Some("bs");
    let text = generate_document(language, 1 << 20);
    let mut document = Document::new(&text);
    let mut state = SyntaxState::new(language);
    state.parse(&document.snapshot());
    let middle = text.len() / 2; let line = text[..middle].rfind('\n').unwrap() + 1;
    let mut cursor = line + text[line..].bytes().take_while(|b| *b == b' ').count();
    let typed = "let valor_atual = calcular(indice, \"texto\");\n";
    let mut results = vec![];
    for i in 0..400 {
        let (range, ins, label) = if backspace {
            let mut s = cursor - 1; while !document.is_char_boundary(s) { s -= 1; }
            let snap = document.snapshot(); let l = snap.slice_to_string(s..cursor); (s..cursor, "", format!("apagar {:?}", l))
        } else { let c = &typed[i % typed.len()..][..1]; (cursor..cursor, c, format!("digitar {:?} (tecla {})", c, i)) };
        let edit = document.replace(range, ins);
        cursor = if backspace { edit.start_byte } else { edit.new_end_byte };
        state.edit(&edit);
        let snap = document.snapshot();
        let t = Instant::now(); state.parse(&snap); let e = t.elapsed();
        results.push((e, label, state.host_has_error()));
    }
    let mut sorted = results.clone(); sorted.sort_by_key(|r| std::cmp::Reverse(r.0));
    println!("{} {}: mediana {:?}", language.name(), if backspace {"apagar"} else {"digitar"}, { let mut v: Vec<_> = results.iter().map(|r| r.0).collect(); v.sort(); v[v.len()/2] });
    for r in sorted.iter().take(8) { println!("  {:?} {} erro={}", r.0, r.1, r.2); }
}
