//! Fração de bytes não reconhecidos (proteção de gramática) para arquivos
//! reais. Uso: cargo run --release --example error_fraction -- <rust|typescript|markdown|swift> <arquivo>...
use poc_syntax::language::LanguageId;
use poc_syntax::policy::HighlightBudget;
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::Document;

fn main() {
    let mut args = std::env::args().skip(1);
    let name = args.next().expect("linguagem");
    let language = LanguageId::ALL_HOSTS.into_iter().find(|l| l.name() == name).expect("linguagem conhecida");
    let limit = HighlightBudget::default().error_fraction_limit;
    for path in args {
        let text = std::fs::read_to_string(&path).expect("ler arquivo");
        let mut state = SyntaxState::new(language);
        let started = std::time::Instant::now();
        state.parse(&Document::new(&text).snapshot());
        let parse = started.elapsed();
        let started = std::time::Instant::now();
        let fraction = state.error_fraction();
        let measure = started.elapsed();
        let verdict = if fraction > limit { "desligado" } else { "mantido" };
        // Custo de um pedido no modo janela, no meio do arquivo (uma medição,
        // indicativa: não é benchmark).
        let snapshot = Document::new(&text).snapshot();
        let middle = snapshot.line_start_of_byte(text.len() / 2);
        let viewport = middle..snapshot.byte_of_line(snapshot.line_of_byte(middle) + 60);
        let budget = HighlightBudget::default();
        let window = snapshot.char_safe_range(budget.window_for(&viewport, text.len(), |b| snapshot.line_start_of_byte(b)));
        let started = std::time::Instant::now();
        let piece = Document::new(&snapshot.slice_to_string(window.clone())).snapshot();
        let mut windowed = SyntaxState::new(language);
        windowed.parse(&piece);
        let spans = windowed.highlight(&piece, viewport.start - window.start..viewport.end - window.start);
        let window_cost = started.elapsed();
        println!(
            "{path}: {:.2}% não reconhecido ({verdict}); parse {parse:.1?}, medição {measure:.1?}; janela de {} KiB: {window_cost:.1?}, {} spans",
            fraction * 100.0,
            window.len() >> 10,
            spans.len()
        );
    }
}
