use poc_syntax::generator::generate_document;
use poc_syntax::language::LanguageId;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::Document;
fn main() {
    for id in [LanguageId::Rust, LanguageId::TypeScript, LanguageId::Swift, LanguageId::Markdown, LanguageId::MarkdownInline] { let t = std::time::Instant::now(); poc_syntax::language::config(id); println!("query {:?}: {:?}", id, t.elapsed()); }
    for id in LanguageId::ALL_HOSTS {
        let text = generate_document(id, 8 * 1024);
        let doc = Document::new(&text);
        let snap = doc.snapshot();
        let mut s = SyntaxState::new(id);
        let st = s.parse(&snap);
        let spans = s.highlight(&snap, 0..text.len().min(3000));
        println!("{:?} err={} layers={} ranges={} spans={} {:?}", id, s.host_has_error(), s.injection_layer_count(), st.injection_ranges, spans.len(), st);
        if s.host_has_error() { let sx = s.sexp(); let i = sx.find("ERROR").or(sx.find("MISSING")).unwrap(); println!("  ...{}", &sx[i.saturating_sub(300)..(i+200).min(sx.len())]); }
        for sp in spans.iter().take(12) { print!("[{:?} {:?}] ", &text[sp.start..sp.end], sp.style); } println!();
    }
}
