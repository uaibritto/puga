//! Investigação de divergências do teste diferencial (descartável).
use poc_syntax::generator::{DeterministicRandom, generate_document, random_edit};
use poc_syntax::language::LanguageId;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::Document;
fn main() {
    let args: Vec<String> = std::env::args().collect();
    let language = match args[1].as_str() { "swift" => LanguageId::Swift, "md" => LanguageId::Markdown, "ts" => LanguageId::TypeScript, _ => LanguageId::Rust };
    let seed: u64 = args[2].parse().unwrap();
    let edits: usize = args[3].parse().unwrap();
    let mut mirror = generate_document(language, 48 * 1024);
    let mut document = Document::new(&mirror);
    let mut random = DeterministicRandom::new(seed);
    let mut state = SyntaxState::new(language);
    state.parse(&document.snapshot());
    for step in 0..edits {
        let (range, text) = random_edit(&mut random, &mirror, language);
        // consome a mesma sequência aleatória que o teste
        let _ = random.chance(75);
        mirror.replace_range(range.clone(), &text);
        let edit = document.replace(range.clone(), &text);
        state.edit(&edit);
        let snapshot = document.snapshot();
        state.parse(&snapshot);
        let mut fresh = SyntaxState::new(language);
        fresh.parse(&snapshot);
        let (a, b) = (state.dump(), fresh.dump());
        if a != b && std::env::var("COUNT").is_ok() {
            let hl = state.highlight(&snapshot, 0..snapshot.byte_len()) == fresh.highlight(&snapshot, 0..snapshot.byte_len());
            println!("div {step} host_err inc={} zero={} destaque_igual={hl} dump_host_igual={}", state.host_has_error(), fresh.host_has_error(), a.split("\n# ").next()==b.split("\n# ").next());
            if std::env::var("NORESET").is_err() { state = fresh; } continue;
        }
        if a != b {
            let line = a.lines().zip(b.lines()).position(|(x, y)| x != y).unwrap();
            println!("diverge na edição {step}: {:?} -> {:?} camada {:?}", range, text, a.lines().take(line).filter(|l| l.starts_with("# ")).last());
            for (i,(x,y)) in a.lines().zip(b.lines()).enumerate().skip(line.saturating_sub(3)).take(12) { println!("   {i} {x:<70} | {y}"); }
            println!("  inc:  {:?}\n  zero: {:?}", a.lines().nth(line), b.lines().nth(line));
            println!("  host com erro: inc={} zero={}", state.host_has_error(), fresh.host_has_error());
            let lo = edit.start_byte.saturating_sub(200); let lo = (0..=lo).rev().find(|&i| mirror.is_char_boundary(i)).unwrap();
            let hi = (edit.new_end_byte + 200).min(mirror.len()); let hi = (hi..=mirror.len()).find(|&i| mirror.is_char_boundary(i)).unwrap();
            println!("  texto: {:?}", &mirror[lo..hi]);
            std::fs::write("/tmp/claude-501/div.txt", &mirror).ok();
            return;
        }
    }
    println!("sem divergência em {edits} edições (reparse a cada edição)");
}
