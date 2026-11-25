//! Destaque de sintaxe (bloco 6, S1, ADR 0004).
//!
//! - diferencial: depois de cada edição, o parse incremental dá o mesmo resultado que
//!   um parse do zero do mesmo texto (árvore idêntica sem erros; estilos idênticos fora
//!   das regiões de erro com erros);
//! - scanner C da gramática do Rust e entradas malformadas: strings brutas, comentários
//!   aninhados, construções sem fim, aninhamento profundo, linha de 100 mil
//!   caracteres, bytes nulos, entradas aleatórias e mutadas, com limite de tempo;
//! - modos, pedidos antigos, agrupamento e cancelamento, proteção contra atualização
//!   destrutiva, conversão para UTF-16.
//!
//! Não é fuzzing guiado por cobertura (pendência registrada no STATE.md): é teste
//! aleatório com sementes fixas e mutação de exemplos.

use std::time::{Duration, Instant};

use orka_core::syntax::{COMPLETE_LIMIT_BYTES, HighlightBudget, HighlightMode, Highlighter, Style, StyleSpan, SyntaxLanguage, SyntaxResult, WINDOW_LIMIT_BYTES};
use orka_core::{Document, SearchQuery};

const SAMPLE: &str = include_str!("../src/edit.rs");

struct Lcg(u64);
impl Lcg {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        self.0 >> 33
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n.max(1)
    }
}

fn doc_with(text: &str) -> Document {
    let mut d = Document::new_untitled();
    d.replace_selection(text).unwrap();
    d.set_selection(0, 0).unwrap();
    d.enable_syntax(SyntaxLanguage::Rust);
    d
}

fn text(d: &Document) -> String {
    String::from_utf8(d.bytes()).unwrap()
}

/// Pede o documento inteiro, processa e aceita.
fn highlight_all(d: &mut Document, h: &mut Highlighter) -> SyntaxResult {
    let req = d.syntax_request(0, u64::MAX, 0).unwrap();
    let r = h.process(&req).expect("pedido não superado é processado");
    d.accept_syntax(r.clone());
    r
}

/// Parse do zero do mesmo texto.
fn fresh(t: &str) -> (SyntaxResult, Highlighter) {
    let mut d = doc_with(t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let r = highlight_all(&mut d, &mut h);
    (r, h)
}

/// Estilo de cada byte (0 = sem estilo).
fn paint(spans: &[StyleSpan], len: usize) -> Vec<u8> {
    let mut p = vec![0u8; len];
    for s in spans {
        p[s.start..s.end].fill(s.style as u8);
    }
    p
}

/// Trechos ordenados, sem sobreposição, dentro do texto e em limites de caractere.
fn check_spans(spans: &[StyleSpan], t: &str) {
    let mut last = 0;
    for s in spans {
        assert!(s.start < s.end && s.start >= last && s.end <= t.len(), "trecho inválido {s:?}");
        assert!(t.is_char_boundary(s.start) && t.is_char_boundary(s.end), "trecho fora de limite de caractere {s:?}");
        last = s.end;
    }
}

fn boundary(t: &str, rng: &mut Lcg) -> usize {
    let mut i = rng.below(t.len() as u64 + 1) as usize;
    while !t.is_char_boundary(i) {
        i -= 1;
    }
    i
}

const PIECES: &[&str] = &[
    "fn ", "{", "}", "(", ")", "\"", "r#\"", "\"#", "/*", "*/", "//", "\n", "\r\n", "'a", "'", "x", "ç", "🙂", "日本", "let ", ";", "#[", "]", "<", ">", "::", "b'", "\\", "0x1F", "1.5e3",
    "match ", "=> ", "|", "&", "'static", "r\"", " ", "\t", "\0", "/// ", "//! ", "/** ", "macro_rules! ", "$x:expr", "?", "...", "async ", ".await",
];

const BALANCED: &[&str] = &[
    "fn f(a: u32) -> u32 { a + 1 }\n",
    "// comentário 🙂\n",
    "static S: &str = \"olá\\n\";\n",
    "/* bloco /* aninhado */ */\n",
    "const R: &str = r#\"bruta \" com aspas\"#;\n",
    "#[derive(Debug)]\nstruct S<'a> { x: &'a str }\n",
    "impl S<'_> { fn g(&self) -> usize { self.x.len() } }\n",
    "const N: u64 = 0x1F;\n",
    "fn h(v: Option<u8>) -> u8 { match v { Some(x) => x, None => 0 } }\n",
    "macro_rules! m { ($e:expr) => { $e }; }\n",
    "\n",
    "\r\n",
];

/// Diferencial: edições aleatórias (inserir, apagar, trocar, desfazer, refazer,
/// substituir tudo) e, a cada passo, incremental × do zero.
#[test]
fn incremental_igual_ao_parse_do_zero() {
    let mut steps = 0;
    let mut with_error = 0;
    let mut guarded = 0;
    let mut unrecognized = 0;
    for seed in 1..=8u64 {
        let mut rng = Lcg(seed);
        // Sementes 1–4: recortes do exemplo (já começam quebrados) e edições quaisquer;
        // 5–8: o arquivo inteiro (válido) e edições que tendem a manter o texto válido.
        let start = if seed > 4 { SAMPLE } else { &SAMPLE[..SAMPLE.char_indices().nth(4000 * seed as usize).map_or(SAMPLE.len(), |(i, _)| i)] };
        let mut d = doc_with(start);
        let mut h = Highlighter::new(SyntaxLanguage::Rust);
        highlight_all(&mut d, &mut h);
        for _ in 0..150 {
            let t = text(&d);
            let balanced = seed > 4;
            if balanced {
                // Edições que mantêm o texto quase sempre válido: trechos completos no
                // começo de uma linha, linhas inteiras apagadas, identificadores digitados.
                let starts: Vec<usize> = std::iter::once(0).chain(t.match_indices('\n').map(|(i, _)| i + 1)).collect();
                // Linhas de nível superior (começam sem indentação nem fechamento).
                let top: Vec<usize> = starts.iter().copied().filter(|&i| t[i..].starts_with(['/', 'p', 'f', 'i', '#', 'u', 'c', 's'])).collect();
                let pool = if top.is_empty() { &starts } else { &top };
                let line = pool[rng.below(pool.len() as u64) as usize];
                match rng.below(4) {
                    0 => {
                        let piece = BALANCED[rng.below(BALANCED.len() as u64) as usize];
                        d.edit(line as u64..line as u64, piece).unwrap();
                    }
                    1 => {
                        // Apaga uma linha de comentário ou em branco.
                        let end = t[line..].find('\n').map_or(t.len(), |i| line + i + 1);
                        let trimmed = t[line..end].trim();
                        if trimmed.is_empty() || (trimmed.starts_with("//") && !trimmed.contains("/*")) {
                            d.edit(line as u64..end as u64, "").unwrap();
                        }
                    }
                    2 => {
                        // Digita dentro de um identificador (entre duas letras).
                        let at = boundary(&t, &mut rng);
                        let b = t.as_bytes();
                        let in_line = &t[t[..at].rfind('\n').map_or(0, |i| i + 1)..t[at..].find('\n').map_or(t.len(), |i| at + i)];
                        // Fora de macros (`$e:expr` com um x a mais deixa de ser válido).
                        if at > 0 && at < b.len() && b[at - 1].is_ascii_lowercase() && b[at].is_ascii_lowercase() && !in_line.contains('$') {
                            d.edit(at as u64..at as u64, "x").unwrap();
                        }
                    }
                    _ => {
                        d.undo();
                    }
                }
            } else {
            match rng.below(10) {
                0..=4 => {
                    let at = boundary(&t, &mut rng) as u64;
                    let piece: String = (0..=rng.below(3)).map(|_| PIECES[rng.below(PIECES.len() as u64) as usize]).collect();
                    d.edit(at..at, &piece).unwrap();
                }
                5..=6 => {
                    let a = boundary(&t, &mut rng);
                    let mut b = (a + rng.below(40) as usize).min(t.len());
                    while !t.is_char_boundary(b) {
                        b += 1;
                    }
                    d.edit(a as u64..b as u64, "").unwrap();
                }
                7 => {
                    d.undo();
                }
                8 => {
                    d.redo();
                }
                _ => {
                    // Substituir tudo: caminho em massa, parse do zero.
                    let rev = d.revision();
                    let r = d.search_snapshot().find_all(&SearchQuery { needle: "self".into(), case_sensitive: true, whole_word: true }, 10_000).unwrap();
                    let ranges: Vec<_> = r.ranges.iter().map(|x| x.start..x.end).collect();
                    if !ranges.is_empty() {
                        d.replace_ranges(&ranges, "this", rev).unwrap();
                    }
                }
            }
            }
            // Às vezes duas edições antes do pedido (várias edições num pedido).
            if rng.below(4) == 0 {
                continue;
            }
            let inc = highlight_all(&mut d, &mut h);
            let t = text(&d);
            let (full, fh) = fresh(&t);
            check_spans(&inc.spans, &t);
            check_spans(&d.syntax_spans(), &t);
            // Diferente só quando a proteção contra atualização destrutiva segurou os
            // estilos anteriores (resultado com erro que apagaria mais da metade).
            if d.syntax_spans() != inc.spans {
                assert!(inc.has_error, "estilos exibidos diferentes do resultado sem erro");
                guarded += 1;
            }
            steps += 1;
            // O texto ficou tão quebrado que o parse do zero desligaria o destaque (mais da
            // metade não reconhecida no primeiro parse): não há o que comparar.
            if full.mode != HighlightMode::Complete {
                unrecognized += 1;
                continue;
            }
            let (a, b) = (paint(&inc.spans, t.len()), paint(&full.spans, t.len()));
            if !inc.has_error && !full.has_error {
                assert_eq!(h.tree_sexp(), fh.tree_sexp(), "árvore incremental diferente da do zero (semente {seed})");
                assert_eq!(a, b, "estilos diferentes sem erros (semente {seed})");
            } else {
                with_error += 1;
                let mut masked = vec![false; t.len()];
                for r in h.error_ranges().into_iter().chain(fh.error_ranges()) {
                    // A região do erro e a linha em volta podem ser interpretadas de outro jeito.
                    let s = t[..r.start.min(t.len())].rfind('\n').map_or(0, |i| i + 1);
                    let e = t[r.end.min(t.len())..].find('\n').map_or(t.len(), |i| r.end + i);
                    masked[s..e].fill(true);
                }
                let differ = (0..t.len()).filter(|&i| !masked[i] && a[i] != b[i]).count();
                if differ > 0 {
                    let i = (0..t.len()).find(|&i| !masked[i] && a[i] != b[i]).unwrap();
                    let mut c0 = i.saturating_sub(80); while !t.is_char_boundary(c0) { c0 -= 1; }
                    let mut c1 = (i + 80).min(t.len()); while !t.is_char_boundary(c1) { c1 += 1; }
                    eprintln!("DIF em {i}: inc={} zero={} erros inc={:?} zero={:?}\n---\n{}\n---", a[i], b[i], h.error_ranges(), fh.error_ranges(), &t[c0..c1]);
                }
                assert!(differ == 0, "{differ} bytes com estilo diferente fora das regiões de erro (semente {seed})");
            }
        }
    }
    println!("diferencial: {steps} comparações: {} sem erro (árvore idêntica exigida), {with_error} com erro na árvore, {guarded} seguradas pela proteção, {unrecognized} sem comparação (texto não reconhecido)", steps - with_error - unrecognized);
}

/// Processa com limite de tempo e confere os trechos.
fn survives(t: &str, limit: Duration) -> SyntaxResult {
    let mut d = doc_with(t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let start = Instant::now();
    let r = highlight_all(&mut d, &mut h);
    let took = start.elapsed();
    assert!(took < limit, "parse de {} bytes levou {took:?}", t.len());
    check_spans(&r.spans, t);
    r
}

#[test]
fn scanner_c_casos_extremos() {
    let limit = Duration::from_secs(2);
    let style_at = |t: &str, needle: &str| -> Option<Style> {
        let r = survives(t, limit);
        let at = t.find(needle).unwrap();
        r.spans.iter().find(|s| s.start <= at && at < s.end).map(|s| s.style)
    };
    // Strings brutas com vários #, com aspas e # dentro.
    assert_eq!(style_at("let a = r###\"x \"## y\"###; let b = 1;", "y"), Some(Style::String));
    assert_eq!(style_at("let a = br#\"\"\"#;", "\"\"\""), Some(Style::String));
    // Comentário de bloco aninhado: o código depois do fechamento externo não é comentário.
    let t = "/* a /* b */ c */ fn f() {}";
    assert_eq!(style_at(t, "c */"), Some(Style::Comment));
    assert_eq!(style_at(t, "fn"), Some(Style::Keyword));
    // Construções sem fim: não travam nem quebram.
    for t in ["let s = \"abc", "/* sem fim", "/* /* */", "let r = r##\"abc\"#", "let c = '", "let c = b'\\", "fn f( { [ <", "'a 'b 'c", "r#", "br", "\\u{", "\"\\u{110000}\""] {
        survives(t, limit);
    }
    // Aninhamento profundo (pilha explícita no parser; nossa contagem de erros também).
    survives(&"(".repeat(50_000), limit);
    survives(&"{".repeat(50_000), limit);
    survives(&"/*".repeat(20_000), limit);
    survives(&format!("fn f() {{ {} }}", "[".repeat(20_000)), limit);
    // Linha de 100 mil caracteres (código e string).
    survives(&format!("let a = [{}];", "1, ".repeat(33_000)), limit);
    survives(&format!("let a = \"{}\";", "ç".repeat(100_000)), limit);
    // Bytes nulos e caracteres de controle.
    survives("fn \0 main() { let \0 = \"\0\"; } \u{1}\u{7f}", limit);
    survives(&"\0".repeat(10_000), limit);
    // Vazio, só espaço, BOM-like, CR isolado.
    for t in ["", " ", "\n\n\n", "\u{feff}fn f(){}", "fn f(){}\r\rlet a=1;\r"] {
        survives(t, limit);
    }
}

/// Entradas aleatórias e mutações de código real, com limite de tempo por parse.
/// `PUGA_SYNTAX_FUZZ_SECS` aumenta a duração (padrão: 20 s).
#[test]
fn entradas_aleatorias_e_mutadas() {
    let secs: u64 = std::env::var("PUGA_SYNTAX_FUZZ_SECS").ok().and_then(|s| s.parse().ok()).unwrap_or(20);
    let deadline = Instant::now() + Duration::from_secs(secs);
    let alphabet: Vec<char> = "fnletmatchr#\"'/*\\{}()[]<>;:,.!?&|^%$@~`=+-_0123456789 \t\n\r\0çé日🙂".chars().collect();
    let mut rng = Lcg(42);
    let (mut cases, mut worst) = (0u64, Duration::ZERO);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    while Instant::now() < deadline {
        let t: String = if rng.below(2) == 0 {
            (0..rng.below(4000)).map(|_| alphabet[rng.below(alphabet.len() as u64) as usize]).collect()
        } else {
            // Mutação: recorta um trecho do exemplo e embaralha pedaços dele.
            let mut t = SAMPLE[..boundary(SAMPLE, &mut rng)].to_string();
            for _ in 0..rng.below(30) {
                let a = boundary(&t, &mut rng);
                match rng.below(3) {
                    0 => t.insert_str(a, PIECES[rng.below(PIECES.len() as u64) as usize]),
                    1 => {
                        let mut b = (a + rng.below(200) as usize).min(t.len());
                        while !t.is_char_boundary(b) {
                            b += 1;
                        }
                        t.replace_range(a..b, "");
                    }
                    _ => {
                        let b = boundary(&t, &mut rng);
                        let piece = t[a.min(b)..a.max(b)].chars().take(300).collect::<String>();
                        t.insert_str(boundary(&t, &mut rng), &piece);
                    }
                }
            }
            t
        };
        let start = Instant::now();
        // Alterna entre highlighter reaproveitado (pedido com reset), documento novo e
        // modo janela com viewport, trecho e margem aleatórios (cortes em qualquer byte).
        let mut d = doc_with(&t);
        let r = match rng.below(3) {
            0 => h.process(&d.syntax_request(0, u64::MAX, 0).unwrap()),
            1 => Highlighter::new(SyntaxLanguage::Rust).process(&d.syntax_request(0, u64::MAX, 0).unwrap()),
            _ => {
                let n = t.len() as u64 + 1;
                let (a, b) = (rng.below(n) as usize, rng.below(n) as usize);
                let (c, e) = (rng.below(n) as usize, rng.below(n) as usize);
                let budget = HighlightBudget { complete_limit: 0, window_margin: rng.below(2048) as usize, window_viewport_max: 1 + rng.below(4096) as usize, ..HighlightBudget::default() };
                let req = d.syntax_request_bytes(a.min(b)..a.max(b), c.min(e)..c.max(e)).unwrap();
                let r = Highlighter::with_budget(SyntaxLanguage::Rust, budget).process(&req);
                if let Some(r) = &r
                    && let Some(w) = &r.window
                {
                    assert!(t.is_char_boundary(w.start) && t.is_char_boundary(w.end) && w.start <= w.end);
                    assert!(r.spans.iter().all(|s| s.start >= w.start && s.end <= w.end));
                }
                r
            }
        }
        .unwrap();
        worst = worst.max(start.elapsed());
        check_spans(&r.spans, &t);
        let mode = r.mode;
        assert!(d.accept_syntax(r) || mode != HighlightMode::Complete);
        // Conversão para UTF-16 em limites quaisquer, sem pânico.
        let lines = t.split('\n').count() as u64;
        let line = rng.below(lines);
        let _ = d.syntax_lines(line, 3, rng.below(200));
        let _ = d.syntax_runs(line, rng.below(300), rng.below(300));
        cases += 1;
    }
    assert!(worst < Duration::from_secs(2), "pior parse {worst:?}");
    println!("aleatórias e mutadas: {cases} entradas em {secs} s, pior parse {worst:?}");
}

/// Documento de `n` bytes (aproximados) de código Rust válido.
fn code(n: usize) -> String {
    let line = "let x: u32 = 1; // comentario\n";
    format!("fn f() {{\n{}}}\n", line.repeat(n / line.len()))
}

/// Ajusta o documento para `n` bytes, apagando ou acrescentando linhas no meio.
fn resize(d: &mut Document, n: usize) {
    let len = d.bytes().len();
    let line = "let x: u32 = 1; // comentario\n";
    let at = 9u64; // depois de "fn f() {\n"
    // Linhas inteiras e o resto em espaços: o tamanho fica exato.
    if n < len {
        let cut = len - n;
        let whole = cut / line.len() * line.len();
        d.edit(at..at + whole as u64, "").unwrap();
        let rest = cut - whole;
        // Tira o resto de dentro de um comentário (o texto continua válido).
        let c = String::from_utf8(d.bytes()).unwrap().find("// ").unwrap() as u64 + 3;
        d.edit(c..c + rest as u64, "").unwrap();
    } else {
        let add = n - len;
        d.edit(at..at, &(line.repeat(add / line.len()) + &" ".repeat(add % line.len()))).unwrap();
    }
}

fn small_budget() -> HighlightBudget {
    HighlightBudget { complete_limit: 10_000, window_limit: 50_000, window_margin: 1_000, ..HighlightBudget::default() }
}

#[test]
fn modos_tamanho_e_histerese() {
    // Limites pequenos injetados: completo até 10 000, janela até 50 000 bytes.
    let mut d = doc_with(&code(9_000));
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, small_budget());
    let mut step = |d: &mut Document, n: usize, expected: HighlightMode| {
        resize(d, n);
        let r = highlight_all(d, &mut h);
        assert_eq!(r.mode, expected, "{} bytes", d.bytes().len());
        assert_eq!(d.highlight_mode(), Some(expected));
        assert_eq!(r.window.is_some(), expected.is_window());
        assert_eq!(r.spans.is_empty(), matches!(expected, HighlightMode::OffTooLarge), "{expected:?}");
        r
    };
    step(&mut d, 9_000, HighlightMode::Complete);
    step(&mut d, 10_500, HighlightMode::WindowTooLarge); // passou do limite: sai
    step(&mut d, 9_600, HighlightMode::WindowTooLarge); // abaixo do limite, acima de 90%: fica
    step(&mut d, 8_800, HighlightMode::Complete); // abaixo de 90%: volta
    step(&mut d, 10_000, HighlightMode::Complete); // no limite: continua completo
    step(&mut d, 50_600, HighlightMode::OffTooLarge); // acima do limite da janela
    step(&mut d, 47_000, HighlightMode::OffTooLarge); // acima de 90% de 50 000: fica
    step(&mut d, 44_000, HighlightMode::WindowTooLarge); // volta à janela
    step(&mut d, 50_000, HighlightMode::WindowTooLarge); // no limite: continua na janela
    step(&mut d, 8_000, HighlightMode::Complete); // encolheu de uma vez: completo
    // Abrir já entre os limites: janela; acima: desligado.
    let mut d = doc_with(&code(20_000));
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, small_budget());
    assert_eq!(highlight_all(&mut d, &mut h).mode, HighlightMode::WindowTooLarge);
    let mut d = doc_with(&code(60_000));
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, small_budget());
    assert_eq!(highlight_all(&mut d, &mut h).mode, HighlightMode::OffTooLarge);
    // Limites reais do ADR.
    let b = HighlightBudget::default();
    assert_eq!(b.complete_limit, COMPLETE_LIMIT_BYTES);
    assert_eq!(COMPLETE_LIMIT_BYTES, (192 << 20) / 47);
    assert_eq!(b.window_limit, WINDOW_LIMIT_BYTES);
    assert_eq!(WINDOW_LIMIT_BYTES, 128 << 20);
    assert_eq!((b.window_margin, b.hysteresis), (32 << 10, 0.10));
    assert_eq!(b.mode_for_size(COMPLETE_LIMIT_BYTES, None), HighlightMode::Complete);
    assert_eq!(b.mode_for_size(COMPLETE_LIMIT_BYTES + 1, Some(HighlightMode::Complete)), HighlightMode::WindowTooLarge);
    assert_eq!(b.mode_for_size(COMPLETE_LIMIT_BYTES * 9 / 10 + 1, Some(HighlightMode::WindowTooLarge)), HighlightMode::WindowTooLarge);
    assert_eq!(b.mode_for_size(COMPLETE_LIMIT_BYTES * 9 / 10 - 1, Some(HighlightMode::WindowTooLarge)), HighlightMode::Complete);
    assert_eq!(b.mode_for_size(WINDOW_LIMIT_BYTES, Some(HighlightMode::WindowTooLarge)), HighlightMode::WindowTooLarge);
    assert_eq!(b.mode_for_size(WINDOW_LIMIT_BYTES + 1, Some(HighlightMode::WindowTooLarge)), HighlightMode::OffTooLarge);
    assert_eq!(b.mode_for_size(WINDOW_LIMIT_BYTES - 1, Some(HighlightMode::OffTooLarge)), HighlightMode::OffTooLarge);
    assert_eq!(b.mode_for_size(WINDOW_LIMIT_BYTES * 9 / 10 - 1, Some(HighlightMode::OffTooLarge)), HighlightMode::WindowTooLarge);
    // Arquivo de verdade acima de 4,1 MiB, com o orçamento padrão: janela.
    let mut d = doc_with(&code(COMPLETE_LIMIT_BYTES + 100_000));
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let r = highlight_all(&mut d, &mut h);
    assert_eq!(r.mode, HighlightMode::WindowTooLarge);
    assert!(!r.spans.is_empty());
}

/// Código real e variado: fontes do núcleo, concatenadas.
const CORPUS: &[&str] = &[
    include_str!("../src/edit.rs"),
    include_str!("../src/search.rs"),
    include_str!("../src/document.rs"),
    include_str!("../src/recovery.rs"),
    include_str!("../src/viewport.rs"),
    include_str!("../src/syntax.rs"),
    include_str!("../src/indent.rs"),
    include_str!("../src/lines.rs"),
];

/// Pedido das linhas `first..first+count` (viewport) com `margin` linhas de folga.
fn request_lines(d: &mut Document, h: &mut Highlighter, first: u64, count: u64, margin: u64) -> SyntaxResult {
    let req = d.syntax_request(first, count, margin).unwrap();
    let r = h.process(&req).unwrap();
    d.accept_syntax(r.clone());
    r
}

#[test]
fn janela_alinhada_e_limitada() {
    let t = CORPUS.concat();
    let budget = HighlightBudget { complete_limit: 0, ..HighlightBudget::default() };
    let mut d = doc_with(&t);
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, budget);
    let lines = t.lines().count() as u64;
    for first in [0, lines / 3, lines / 2, lines - 50] {
        let r = request_lines(&mut d, &mut h, first, 50, 10);
        assert_eq!(r.mode, HighlightMode::WindowTooLarge);
        let w = r.window.clone().unwrap();
        // Viewport ± 32 KiB; início no começo de uma linha (ou no começo do texto).
        assert!(w.start == 0 || t.as_bytes()[w.start - 1] == b'\n', "início alinhado à linha");
        assert!(w.start <= r.viewport.start.saturating_sub(32 << 10) && r.viewport.start.saturating_sub(32 << 10) - w.start <= 32 << 10);
        // Fim: viewport + 32 KiB, avançado até o próximo limite de caractere (o texto
        // de teste são as fontes do núcleo, que têm acentos).
        let mut end = (r.viewport.end + (32 << 10)).min(t.len());
        while !t.is_char_boundary(end) {
            end += 1;
        }
        assert_eq!(w.end, end);
        // Estilos só dentro da janela e do trecho pedido.
        check_spans(&r.spans, &t);
        assert!(r.spans.iter().all(|s| s.start >= w.start.max(r.range.start) && s.end <= w.end.min(r.range.end)));
        assert!(!r.spans.is_empty());
    }
    // Uma linha gigante (sem quebras): a janela corta em bytes e não vira o documento.
    let long = format!("fn f() {{ {} }}", "let a = \"ç\"; ".repeat(400_000));
    let mut d = doc_with(&long);
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, budget);
    let mid = long.len() / 2;
    let req = d.syntax_request_bytes(mid..mid + 4096, mid - 1000..mid + 5096).unwrap();
    let r = h.process(&req).unwrap();
    let w = r.window.clone().unwrap();
    assert!(w.len() <= 4096 + 2 * (32 << 10) + 4, "janela de {} bytes", w.len());
    assert!(w.start >= mid - (32 << 10) - 4);
    check_spans(&r.spans, &long);
    assert!(r.spans.iter().any(|s| s.style == Style::String));
    // Margem que cai no meio de um caractere (texto de várias linhas com "ç", 2 bytes):
    // sem pânico, janela em limites de caractere.
    let accents = "// çççççççççççççççççççç\n".repeat(200);
    let mut da = doc_with(&accents);
    for k in 0..8 {
        let at = 2_000 + k * 2;
        let req = da.syntax_request_bytes(at..at + 10, at..at + 10).unwrap();
        let w = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { window_margin: 1001 + k, ..budget }).process(&req).unwrap().window.unwrap();
        assert!(accents.is_char_boundary(w.start) && accents.is_char_boundary(w.end));
    }
    // Viewport acima do limite (várias linhas longas visíveis): a janela cobre o começo
    // do viewport; o resultado avisa que o destaque é parcial; o que já estava exibido
    // no resto do viewport fica, e nada some.
    let long_lines = (0..40).map(|i| format!("let v{i} = \"{}\"; // fim {i}\n", "x".repeat(40_000))).collect::<String>();
    let mut dl = doc_with(&long_lines);
    let mut full = Highlighter::new(SyntaxLanguage::Rust);
    let all = highlight_all(&mut dl, &mut full);
    assert_eq!(all.mode, HighlightMode::Complete);
    let shown_before = dl.syntax_spans();
    let mut hw = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { complete_limit: 0, ..budget });
    let r = request_lines(&mut dl, &mut hw, 0, 40, 0);
    assert_eq!(r.mode, HighlightMode::WindowTooLarge);
    assert!(r.viewport_clipped && dl.highlight_partial(), "viewport de {} bytes: destaque parcial avisado", r.viewport.len());
    let w = r.window.clone().unwrap();
    assert!(w.end < long_lines.len());
    // Depois da janela, os estilos anteriores continuam (nada some sem aviso).
    let (after, before) = (paint(&dl.syntax_spans(), long_lines.len()), paint(&shown_before, long_lines.len()));
    assert!(after[w.end..].iter().any(|&x| x != 0));
    assert_eq!(after[w.end..], before[w.end..], "fora da janela, os estilos exibidos continuam iguais");
    // Viewport normal de novo: sem aviso.
    request_lines(&mut dl, &mut hw, 0, 2, 0);
    assert!(!dl.highlight_partial());
    // Viewport gigante (a linha inteira como viewport): limitado a 1 MiB + margens.
    let req = d.syntax_request(0, 1, 0).unwrap();
    let r = h.process(&req).unwrap();
    assert!(r.window.unwrap().len() <= (1 << 20) + 2 * (32 << 10) + 4);
}

/// Concordância do modo janela com o modo completo no viewport (ADR 0004, §4: ≥ 98%).
#[test]
fn janela_concorda_com_o_modo_completo() {
    let t = CORPUS.concat();
    let lines = t.lines().count() as u64;
    let mut full_doc = doc_with(&t);
    let mut full = Highlighter::new(SyntaxLanguage::Rust);
    let complete = highlight_all(&mut full_doc, &mut full);
    assert_eq!(complete.mode, HighlightMode::Complete);
    let reference = paint(&complete.spans, t.len());
    let mut d = doc_with(&t);
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { complete_limit: 0, ..HighlightBudget::default() });
    let (mut same, mut total, mut worst) = (0usize, 0usize, 1.0f64);
    let views = 80u64;
    for i in 0..views {
        let first = i * (lines - 60) / views;
        let r = request_lines(&mut d, &mut h, first, 60, 0);
        let got = paint(&r.spans, t.len());
        let v = r.viewport.clone();
        let eq = v.clone().filter(|&b| got[b] == reference[b]).count();
        worst = worst.min(eq as f64 / v.len() as f64);
        same += eq;
        total += v.len();
    }
    let ratio = same as f64 / total as f64;
    println!("concordância janela × completo: {:.2}% no total, pior viewport {:.2}% ({views} viewports de 60 linhas, {} KiB de código)", ratio * 100.0, worst * 100.0, t.len() >> 10);
    assert!(ratio >= 0.98, "concordância {ratio}");
}

#[test]
fn janela_quadruplas_utf16() {
    let line = "let s = \"olá 日本 🙂\"; // ç\r\n";
    let t = format!("fn f() {{\r\n{}}}\r\n", line.repeat(5_000));
    let mut d = doc_with(&t);
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { complete_limit: 0, ..HighlightBudget::default() });
    let r = request_lines(&mut d, &mut h, 2_500, 30, 5);
    assert_eq!(r.mode, HighlightMode::WindowTooLarge);
    let q = d.syntax_lines(2_500, 30, 1 << 20);
    let quads: Vec<[u32; 4]> = q.chunks(4).map(|c| [c[0], c[1], c[2], c[3]]).collect();
    let l16: Vec<u16> = line.trim_end_matches("\r\n").encode_utf16().collect();
    let open = line.find('"').unwrap() as u32; // ASCII antes da aspa
    let comment = line[..line.find("//").unwrap()].encode_utf16().count() as u32;
    for n in 2_500..2_530u32 {
        let mine: Vec<_> = quads.iter().filter(|q| q[0] == n).collect();
        assert!(mine.iter().all(|q| (q[1] + q[2]) as usize <= l16.len()));
        assert!(mine.iter().any(|q| q[1] == open && q[3] == Style::String as u32 && q[2] == "\"olá 日本 🙂\"".encode_utf16().count() as u32), "linha {n}: string em UTF-16");
        assert!(mine.iter().any(|q| q[1] == comment && q[1] + q[2] == l16.len() as u32 && q[3] == Style::Comment as u32), "linha {n}: comentário até antes do \\r");
    }
}

/// Proteção por latência com relógio injetado: o limite de "reparse lento" é zero
/// (todo reparse incremental conta), e o tempo passa só por `process_at`.
#[test]
fn latencia_janela_e_nova_tentativa() {
    let budget = HighlightBudget { slow_reparse: Duration::ZERO, ..HighlightBudget::default() };
    let mut d = doc_with(&code(5_000));
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, budget);
    let t0 = Instant::now();
    let mut now = t0;
    let mut go = |d: &mut Document, h: &mut Highlighter, advance_ms: u64, edit: bool| -> SyntaxResult {
        now += Duration::from_millis(advance_ms);
        if edit {
            d.edit(20..20, " ").unwrap();
        }
        let req = d.syntax_request(0, 40, 0).unwrap();
        let r = h.process_at(&req, now).unwrap();
        d.accept_syntax(r.clone());
        r
    };
    // Primeiro parse (do zero) não conta.
    assert_eq!(go(&mut d, &mut h, 0, false).mode, HighlightMode::Complete);
    // 4 reparses lentos: continua completo; o 5º leva à janela.
    for _ in 0..4 {
        assert_eq!(go(&mut d, &mut h, 100, true).mode, HighlightMode::Complete);
    }
    let r = go(&mut d, &mut h, 100, true);
    assert_eq!(r.mode, HighlightMode::WindowSlow);
    assert_eq!(r.retry_after, Some(Duration::from_secs(2)));
    assert_eq!(h.slow_degradations, 1);
    // Em atividade (pedidos a cada 500 ms), fica na janela, com estilos.
    for _ in 0..6 {
        let r = go(&mut d, &mut h, 500, true);
        assert_eq!(r.mode, HighlightMode::WindowSlow);
        assert!(r.window.is_some() && !r.spans.is_empty());
    }
    // 1,9 s parado: ainda não; 2 s: nova tentativa, de volta ao completo.
    assert_eq!(go(&mut d, &mut h, 1_900, false).mode, HighlightMode::WindowSlow);
    let r = go(&mut d, &mut h, 2_000, false);
    assert_eq!(r.mode, HighlightMode::Complete);
    assert!(r.window.is_none() && !r.spans.is_empty());
    assert_eq!((h.retries, h.retry_idle()), (1, Duration::from_secs(4)));
    // O parse da nova tentativa é do zero e não conta: são precisos mais 5 lentos.
    for _ in 0..4 {
        assert_eq!(go(&mut d, &mut h, 100, true).mode, HighlightMode::Complete);
    }
    assert_eq!(go(&mut d, &mut h, 100, true).retry_after, Some(Duration::from_secs(4)));
    // Intervalo crescente: 4, 8, 16, 32, 60, 60 s.
    for expected in [4u64, 8, 16, 32, 60, 60] {
        assert_eq!(h.mode(), HighlightMode::WindowSlow);
        assert_eq!(go(&mut d, &mut h, expected * 1000 - 1, false).mode, HighlightMode::WindowSlow, "antes de {expected} s");
        assert_eq!(go(&mut d, &mut h, expected * 1000, false).mode, HighlightMode::Complete, "depois de {expected} s");
        for _ in 0..5 {
            go(&mut d, &mut h, 100, true);
        }
    }
    assert_eq!(h.retry_idle(), Duration::from_secs(60));
    // Volta a 2 s depois de 60 s seguidos no modo completo (decisão do fundador).
    assert_eq!(go(&mut d, &mut h, 60_000, false).mode, HighlightMode::Complete);
    assert_eq!(go(&mut d, &mut h, 30_000, true).mode, HighlightMode::Complete); // 30 s
    assert_eq!(go(&mut d, &mut h, 29_999, true).mode, HighlightMode::Complete); // 59,999 s
    assert_eq!(h.retry_idle(), Duration::from_secs(60), "ainda não completou 60 s");
    assert_eq!(go(&mut d, &mut h, 1, true).mode, HighlightMode::Complete); // 60 s
    assert_eq!(h.retry_idle(), Duration::from_secs(2));
    assert_eq!(go(&mut d, &mut h, 100, true).mode, HighlightMode::Complete); // 4º lento
    let r = go(&mut d, &mut h, 100, true); // 5º lento desde a volta
    assert_eq!((r.mode, r.retry_after), (HighlightMode::WindowSlow, Some(Duration::from_secs(2))));
    // Um reparse rápido zera a sequência: com limite alto, nunca degrada.
    let mut d = doc_with(&code(5_000));
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { slow_reparse: Duration::from_secs(3600), ..HighlightBudget::default() });
    for _ in 0..20 {
        assert_eq!(go(&mut d, &mut h, 100, true).mode, HighlightMode::Complete);
    }
    // Arquivo que cresce acima do limite enquanto está na janela por latência: janela
    // por tamanho; ao encolher, a latência continua valendo até a nova tentativa.
    let mut d = doc_with(&code(5_000));
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { slow_reparse: Duration::ZERO, ..small_budget() });
    go(&mut d, &mut h, 0, false);
    for _ in 0..5 {
        go(&mut d, &mut h, 100, true);
    }
    assert_eq!(h.mode(), HighlightMode::WindowSlow);
    resize(&mut d, 12_000);
    assert_eq!(go(&mut d, &mut h, 100, false).mode, HighlightMode::WindowTooLarge);
    resize(&mut d, 5_000);
    assert_eq!(go(&mut d, &mut h, 100, false).mode, HighlightMode::WindowSlow);
    assert_eq!(go(&mut d, &mut h, 2_000, false).mode, HighlightMode::Complete);
}

#[test]
fn modo_nao_reconhecido() {
    // Texto que a gramática do Rust não reconhece (mais da metade em erro).
    let t = "@@ ## $$ ~~ `` ".repeat(2000);
    let mut d = doc_with(&t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let r = highlight_all(&mut d, &mut h);
    assert_eq!(r.mode, HighlightMode::OffUnrecognized);
    // Continua desligado mesmo se o texto virar Rust (até reabrir).
    let len = d.bytes().len() as u64;
    d.edit(0..len, "fn main() {}").unwrap();
    assert_eq!(highlight_all(&mut d, &mut h).mode, HighlightMode::OffUnrecognized);
    // Código Rust com alguns erros não desliga.
    let t = format!("{}\n@@ ## $$\n{}", &SAMPLE[..3000], &SAMPLE[3000..6000]);
    let mut d = doc_with(&t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    assert_eq!(highlight_all(&mut d, &mut h).mode, HighlightMode::Complete);
}

#[test]
fn resultado_antigo_nao_e_aplicado_e_mais_novo_e_deslocado() {
    let mut d = doc_with("fn a() {}\nfn b() {}\n");
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let first = d.syntax_request(0, u64::MAX, 0).unwrap();
    d.edit(0..0, "// x\n").unwrap();
    let second = d.syntax_request(0, u64::MAX, 0).unwrap();
    assert!(first.is_superseded() && !second.is_superseded());
    // A fila processa em ordem; o primeiro pode ser agrupado (superado, sem trabalho).
    let r1 = h.process(&first);
    let r2 = h.process(&second).unwrap();
    assert!(d.accept_syntax(r2.clone()));
    if let Some(r1) = r1 {
        assert!(!d.accept_syntax(r1), "resultado mais antigo que o exibido não é aplicado");
    }
    assert_eq!(d.syntax_spans(), r2.spans);
    // Resultado de uma revisão anterior chega depois de edições: aceito, deslocado.
    let req = d.syntax_request(0, u64::MAX, 0).unwrap();
    d.edit(0..0, "\n\n").unwrap(); // 2 bytes antes de tudo
    let r = h.process(&req).unwrap();
    let spans_before = r.spans.clone();
    assert!(d.accept_syntax(r));
    let shown = d.syntax_spans();
    assert_eq!(shown.len(), spans_before.len());
    for (a, b) in shown.iter().zip(&spans_before) {
        assert_eq!((a.start, a.end, a.style), (b.start + 2, b.end + 2, b.style));
    }
    // Mesma revisão, outro trecho (rolagem): aceito.
    let req = d.syntax_request(1, 1, 0).unwrap();
    let r = h.process(&req).unwrap();
    assert!(d.accept_syntax(r));
}

#[test]
fn edicao_desloca_estilos_exibidos() {
    let mut d = doc_with("let abc = 1;\nlet z = \"s\";\n");
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    highlight_all(&mut d, &mut h);
    let style_at = |d: &Document, at: usize| d.syntax_spans().iter().find(|s| s.start <= at && at < s.end).map(|s| s.style);
    let kw = style_at(&d, 0);
    assert_eq!(kw, Some(Style::Keyword));
    // Digitar no meio da string: herda o estilo antes do novo parse.
    let at = text(&d).find("\"s").unwrap() as u64 + 1;
    d.edit(at..at, "tt").unwrap();
    assert_eq!(style_at(&d, at as usize + 1), Some(Style::String));
    // O texto depois da edição continua com o estilo, deslocado.
    // Inserir uma linha no começo desloca tudo.
    d.edit(0..0, "\n").unwrap();
    assert_eq!(style_at(&d, 1), Some(Style::Keyword));
    assert_eq!(style_at(&d, 0), None);
    // Apagar um trecho com estilo: some, sem sobrar trecho vazio.
    d.edit(1..4, "").unwrap();
    check_spans(&d.syntax_spans(), &text(&d));
}

#[test]
fn agrupamento_e_cancelamento() {
    let mut d = doc_with(SAMPLE);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    highlight_all(&mut d, &mut h);
    // Três pedidos seguidos; os dois primeiros ficam superados.
    let mut reqs = Vec::new();
    for i in 0..3u64 {
        d.edit(i..i, "x").unwrap();
        reqs.push(d.syntax_request(0, u64::MAX, 0).unwrap());
    }
    // Mais pedidos superados que o limite: o terceiro seguido é processado mesmo assim.
    let mut more = Vec::new();
    for i in 0..3u64 {
        d.edit(i..i, "y").unwrap();
        more.push(d.syntax_request(0, u64::MAX, 0).unwrap());
    }
    let results: Vec<_> = reqs.iter().chain(&more[..2]).map(|r| h.process(r)).collect();
    assert!(results[0].is_none() && results[1].is_none(), "superados agrupados");
    assert!(results[2].is_some(), "no máximo 2 descartes seguidos");
    let last = h.process(&more[2]).unwrap();
    assert!(d.accept_syntax(last));
    // O resultado final é o do parse do zero.
    let t = text(&d);
    let (full, _) = fresh(&t);
    assert_eq!(d.syntax_spans(), full.spans);
}

fn manual(seq: u64, revision: u64, range: std::ops::Range<usize>, spans: Vec<StyleSpan>, has_error: bool) -> SyntaxResult {
    SyntaxResult { revision, seq, viewport: range.clone(), range, spans, mode: HighlightMode::Complete, window: None, viewport_clipped: false, has_error, retry_after: None, parse_time: Duration::ZERO, query_time: Duration::ZERO, symbols: None, symbols_requested: false, symbols_time: Duration::ZERO }
}

#[test]
fn protecao_contra_atualizacao_destrutiva() {
    let t = "fn main() { let s = \"uma string longa o bastante para passar de 64 bytes, com folga\"; }\n";
    let mut d = doc_with(t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let good = highlight_all(&mut d, &mut h);
    let styled: usize = good.spans.iter().map(|s| s.end - s.start).sum();
    assert!(styled >= 64);
    let rev = d.revision();
    let mut seq = 1;
    // Resultados com erro que perdem mais da metade: mantidos os anteriores, 3 vezes.
    for _ in 0..3 {
        d.syntax_request(0, 1, 0).unwrap();
        seq += 1;
        assert!(!d.accept_syntax(manual(seq, rev, 0..t.len(), Vec::new(), true)));
        assert_eq!(d.syntax_spans(), good.spans);
    }
    // Na quarta, desiste da proteção.
    d.syntax_request(0, 1, 0).unwrap();
    seq += 1;
    assert!(d.accept_syntax(manual(seq, rev, 0..t.len(), Vec::new(), true)));
    assert!(d.syntax_spans().is_empty());
    // Sem erro na árvore, a perda é legítima e é aplicada logo.
    let mut d = doc_with(t);
    highlight_all(&mut d, &mut h);
    d.syntax_request(0, 1, 0).unwrap();
    d.syntax_request(0, 1, 0).unwrap();
    assert!(d.accept_syntax(manual(3, rev, 0..t.len(), Vec::new(), false)));
    // A perda é medida no viewport: fora dele, um resultado com erro é aplicado logo.
    let two = format!("{t}{t}");
    let mut d = doc_with(&two);
    let good = highlight_all(&mut d, &mut h);
    let rev = d.revision();
    d.syntax_request(1, 1, 0).unwrap();
    d.syntax_request(1, 1, 0).unwrap();
    // Perde todos os estilos da linha 0; a linha 1 (o viewport) fica igual.
    let kept: Vec<StyleSpan> = good.spans.iter().copied().filter(|s| s.start >= t.len()).collect();
    let mut r = manual(3, rev, 0..two.len(), kept.clone(), true);
    r.viewport = t.len()..two.len();
    assert!(d.accept_syntax(r), "perda fora do viewport não aciona a proteção");
    assert_eq!(d.syntax_spans(), kept);
    // A mesma perda dentro do viewport aciona a proteção.
    let mut d = doc_with(&two);
    highlight_all(&mut d, &mut h);
    d.syntax_request(0, 1, 0).unwrap();
    d.syntax_request(0, 1, 0).unwrap();
    let mut r = manual(3, rev, 0..two.len(), kept, true);
    r.viewport = 0..t.len();
    assert!(!d.accept_syntax(r), "perda no viewport aciona a proteção");
}

#[test]
fn quadruplas_utf16() {
    let t = "let s = \"olá\"; // 日本🙂\r\nfn ç() {}\n";
    let mut d = doc_with(t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    highlight_all(&mut d, &mut h);
    let q = d.syntax_lines(0, 3, 1 << 20);
    assert_eq!(q.len() % 4, 0);
    let quads: Vec<[u32; 4]> = q.chunks(4).map(|c| [c[0], c[1], c[2], c[3]]).collect();
    // Toda quádrupla confere com o texto da linha em UTF-16.
    let lines: Vec<&str> = t.split('\n').map(|l| l.strip_suffix('\r').unwrap_or(l)).collect();
    for [line, s, n, style] in &quads {
        let u: Vec<u16> = lines[*line as usize].encode_utf16().collect();
        assert!((s + n) as usize <= u.len(), "quádrupla fora da linha {line}");
        assert!((1..=15).contains(style));
    }
    let find = |line: u32, piece: &str| -> Option<u32> {
        let l = lines[line as usize];
        let at16 = l[..l.find(piece).unwrap()].encode_utf16().count() as u32;
        quads.iter().find(|q| q[0] == line && q[1] <= at16 && at16 < q[1] + q[2]).map(|q| q[3])
    };
    assert_eq!(find(0, "olá"), Some(Style::String as u32));
    assert_eq!(find(0, "🙂"), Some(Style::Comment as u32));
    assert_eq!(find(1, "fn"), Some(Style::Keyword as u32));
    // O comentário termina antes do \r (a coluna final é o fim do conteúdo da linha).
    let comment = quads.iter().find(|q| q[0] == 0 && q[3] == Style::Comment as u32).unwrap();
    assert_eq!(comment[1] + comment[2], lines[0].encode_utf16().count() as u32);
    // Segmento de linha longa: colunas relativas ao início do segmento.
    let from = lines[0].find("//").unwrap() as u64;
    let seg = d.syntax_runs(0, from, from + 3);
    assert_eq!(seg, vec![0, 0, 3, Style::Comment as u32]);
    // Limite de bytes por linha.
    let short = d.syntax_lines(0, 1, 3);
    assert!(short.chunks(4).all(|c| c[1] + c[2] <= 3));
    // Limites no meio de um caractere (o "á" de "olá", o emoji) recuam até o começo
    // dele, sem pânico.
    let a = lines[0].find('á').unwrap() as u64;
    let e = lines[0].find('🙂').unwrap() as u64;
    for (from, to) in [(a + 1, a + 6), (a, e + 2), (e + 1, e + 3), (e + 3, e + 1)] {
        let seg = d.syntax_runs(0, from, to);
        assert!(seg.chunks(4).all(|c| c.len() == 4));
    }
    assert_eq!(d.syntax_runs(0, a + 1, a + 2), d.syntax_runs(0, a, a + 2), "início recua até o começo do caractere");
    for max in 0..40u64 {
        let q = d.syntax_lines(0, 1, max);
        assert!(q.chunks(4).all(|c| c[1] + c[2] <= max as u32));
    }
}

#[test]
fn documento_sem_destaque_nao_registra_nada() {
    let mut d = Document::new_untitled();
    d.replace_selection("fn main() {}").unwrap();
    assert!(d.syntax_request(0, 10, 0).is_none());
    assert!(d.syntax_lines(0, 10, 100).is_empty());
    assert_eq!(d.highlight_mode(), None);
}

/// Medições (rodar em release com `--ignored --nocapture`).
#[test]
#[ignore]
fn medicoes() {
    let base = SAMPLE.repeat((1 << 20) / SAMPLE.len() + 1);
    let near = SAMPLE.repeat(COMPLETE_LIMIT_BYTES / SAMPLE.len());
    for (name, t) in [("1 MiB", &base), ("4 MiB", &near)] {
        let mut d = doc_with(t);
        let mut h = Highlighter::new(SyntaxLanguage::Rust);
        let req = d.syntax_request(0, 80, 0).unwrap();
        let start = Instant::now();
        let r = h.process(&req).unwrap();
        let first = start.elapsed();
        d.accept_syntax(r);
        let (mut parse, mut query, mut total, mut main) = (Vec::new(), Vec::new(), Vec::new(), Vec::new());
        let mid = d.bytes().len() as u64 / 2;
        let mid_line = d.bytes()[..mid as usize].iter().filter(|&&b| b == b'\n').count() as u64;
        for i in 0..200u64 {
            let at = mid + i;
            let m = Instant::now();
            d.edit(at..at, "x").unwrap();
            let req = d.syntax_request(mid_line.saturating_sub(40), 120, 0).unwrap();
            let main_req = m.elapsed();
            let s = Instant::now();
            let r = h.process(&req).unwrap();
            total.push(s.elapsed());
            parse.push(r.parse_time);
            query.push(r.query_time);
            let m = Instant::now();
            d.accept_syntax(r);
            let _ = d.syntax_lines(mid_line.saturating_sub(20), 60, 4096);
            main.push(main_req + m.elapsed());
        }
        let pct = |v: &mut Vec<Duration>, p: f64| {
            v.sort();
            v[((v.len() - 1) as f64 * p) as usize].as_secs_f64() * 1000.0
        };
        println!(
            "{name}: primeiro parse {:.1} ms | por tecla: reparse p50 {:.2} p99 {:.2} ms; consulta p50 {:.2} ms; trabalho total p50 {:.2} p99 {:.2} ms; thread principal p50 {:.3} p99 {:.3} ms",
            first.as_secs_f64() * 1000.0,
            pct(&mut parse, 0.5),
            pct(&mut parse, 0.99),
            pct(&mut query, 0.5),
            pct(&mut total, 0.5),
            pct(&mut total, 0.99),
            pct(&mut main, 0.5),
            pct(&mut main, 0.99),
        );
    }
}


/// Memória residente do processo (KiB), pelo `ps` do sistema.
fn rss_kib() -> u64 {
    let out = std::process::Command::new("ps").args(["-o", "rss=", "-p", &std::process::id().to_string()]).output().unwrap();
    String::from_utf8_lossy(&out.stdout).trim().parse().unwrap()
}

fn pct(v: &mut [Duration], p: f64) -> f64 {
    v.sort();
    v[((v.len() - 1) as f64 * p) as usize].as_secs_f64() * 1000.0
}

/// Arquivos grandes no modo janela (rodar em release com `--ignored --nocapture
/// --test-threads=1`): tempo por pedido, custo na thread principal e memória.
#[test]
#[ignore]
fn medicoes_arquivos_grandes() {
    let corpus = CORPUS.concat();
    let lines_text = |n: usize| -> String {
        let mut t = corpus.repeat(n / corpus.len() + 1);
        let mut cut = n;
        while !t.is_char_boundary(cut) {
            cut -= 1;
        }
        t.truncate(cut);
        t
    };
    let one_line = |n: usize| -> String {
        let unit = "let a = \"ç\"; /* c */ f(1, 2); ";
        unit.repeat(n / unit.len())
    };
    let cases: Vec<(&str, String)> = vec![
        ("100 MiB", lines_text(100 << 20)),
        ("128 MiB (64 KiB abaixo do limite)", lines_text((128 << 20) - (64 << 10))),
        ("128 MiB numa linha só (64 KiB abaixo do limite)", one_line((128 << 20) - (64 << 10))),
        ("128 MiB + 64 KiB", lines_text((128 << 20) + (64 << 10))),
    ];
    for (name, t) in cases {
        let base = rss_kib();
        // O texto de origem continua vivo até o fim: memória liberada no meio da
        // medição seria reaproveitada pelo destaque e esconderia o custo dele.
        let mut d = doc_with(&t);
        let with_doc = rss_kib();
        let mut h = Highlighter::new(SyntaxLanguage::Rust);
        let len = t.len();
        let single = !t.contains('\n');
        // Viewport: 60 linhas no meio (ou 4 KiB no meio da linha única).
        let mid = len / 2;
        let mid_line = if single { 0 } else { t.as_bytes()[..mid].iter().filter(|&&b| b == b'\n').count() as u64 };
        let request = |d: &mut Document| {
            if single { d.syntax_request_bytes(mid..mid + 4096, mid.saturating_sub(4096)..mid + 8192).unwrap() } else { d.syntax_request(mid_line, 60, 20).unwrap() }
        };
        let req = request(&mut d);
        let s = Instant::now();
        let r = h.process(&req).unwrap();
        let first = s.elapsed();
        let mode = r.mode;
        let window = r.window.clone().map_or(0, |w| w.len());
        d.accept_syntax(r);
        let mut peak = rss_kib();
        let (mut work, mut main) = (Vec::new(), Vec::new());
        let at = mid as u64 + 100;
        for i in 0..200u64 {
            let m = Instant::now();
            d.edit(at + i..at + i, "x").unwrap();
            let req = request(&mut d);
            let main_req = m.elapsed();
            let s = Instant::now();
            let r = h.process(&req).unwrap();
            work.push(s.elapsed());
            let m = Instant::now();
            d.accept_syntax(r);
            let _ = if single { d.syntax_runs(0, mid as u64, mid as u64 + 4096) } else { d.syntax_lines(mid_line, 60, 4096) };
            main.push(main_req + m.elapsed());
            if i % 20 == 0 {
                peak = peak.max(rss_kib());
            }
        }
        println!(
            "{name}: modo {mode:?}, janela {} KiB | primeiro pedido {:.1} ms | por tecla: trabalho na fila p50 {:.2} p99 {:.2} máx {:.2} ms; thread principal p50 {:.3} p99 {:.3} ms | memória: documento {} MiB, destaque (pico acima do documento) {:.1} MiB",
            window >> 10,
            first.as_secs_f64() * 1000.0,
            pct(&mut work, 0.5),
            pct(&mut work, 0.99),
            pct(&mut work, 1.0),
            pct(&mut main, 0.5),
            pct(&mut main, 0.99),
            (with_doc.saturating_sub(base)) >> 10,
            peak.saturating_sub(with_doc) as f64 / 1024.0,
        );
        drop(t);
    }
}

/// Casos reais de latência no modo completo, perto do limite de 4,1 MiB: abrir uma
/// string, uma string bruta ou um comentário de bloco no começo do arquivo e continuar
/// digitando (orçamento padrão: 5 reparses seguidos de 100 ms ou mais → janela).
#[test]
#[ignore]
fn medicao_latencia_estrutura_quebrada() {
    let corpus = CORPUS.concat();
    let t = corpus.repeat(COMPLETE_LIMIT_BYTES / corpus.len());
    for (name, opener) in [("aspa", "fn x() { let s = \""), ("string bruta", "const S: &str = r#\""), ("comentário de bloco", "/*")] {
        let mut d = doc_with(&t);
        let mut h = Highlighter::new(SyntaxLanguage::Rust);
        let req = d.syntax_request(0, 60, 20).unwrap();
        let r = h.process(&req).unwrap();
        d.accept_syntax(r);
        let base = rss_kib();
        let (mut times, mut modes, mut peak) = (Vec::new(), Vec::new(), base);
        let mut at = 0u64;
        for piece in [opener, "a", "b", "c", "d", "e", "f", "g", "h", "i"] {
            d.edit(at..at, piece).unwrap();
            at += piece.len() as u64;
            let req = d.syntax_request(0, 60, 20).unwrap();
            let s = Instant::now();
            let r = h.process(&req).unwrap();
            times.push(format!("{:.0}", s.elapsed().as_secs_f64() * 1000.0));
            modes.push(match r.mode { HighlightMode::Complete => "C", HighlightMode::WindowSlow => "J", _ => "?" });
            d.accept_syntax(r);
            peak = peak.max(rss_kib());
        }
        println!("{name} em {} KiB: trabalho por tecla (ms) {:?}; modo após cada tecla {:?} (C completo, J janela por latência); degradações {}; memória acima do documento {:.1} MiB", t.len() >> 10, times, modes, h.slow_degradations, peak.saturating_sub(base) as f64 / 1024.0);
    }
}

/// Religar o destaque (por exemplo, "Salvar como…" de .rs para .txt e de volta, ou
/// reabrir o mesmo documento) descarta os resultados de pedidos anteriores: nunca são
/// aceitos, nem depois de desligar e religar, e a numeração continua.
#[test]
fn religar_nao_aceita_resultados_antigos() {
    let t = "fn a() {}\nfn b() { let s = \"x\"; }\n";
    let mut d = doc_with(t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let shown = highlight_all(&mut d, &mut h);
    assert!(!shown.spans.is_empty());
    // Pedidos emitidos antes de religar, processados por um trabalhador antigo.
    let old1 = d.syntax_request(0, u64::MAX, 0).unwrap();
    d.edit(0..0, "// c\n").unwrap();
    let old2 = d.syntax_request(0, u64::MAX, 0).unwrap();
    // Religar: o pedido em andamento fica superado.
    d.enable_syntax(SyntaxLanguage::Rust);
    assert!(old2.is_superseded(), "religar marca o pedido em andamento como superado");
    assert!(d.syntax_spans().is_empty(), "religar começa sem estilos exibidos");
    // Um pedido superado é agrupado (sem resultado) no máximo 2 vezes seguidas: insistindo,
    // o trabalhador antigo acaba entregando o resultado velho.
    let force = |req: &orka_core::syntax::SyntaxRequest| -> SyntaxResult {
        let mut w = Highlighter::new(SyntaxLanguage::Rust);
        (0..3).find_map(|_| w.process(req)).expect("no máximo 2 descartes seguidos")
    };
    let r1 = force(&old1);
    let r2 = force(&old2);
    assert!(!d.accept_syntax(r1), "resultado de antes de religar recusado");
    assert!(!d.accept_syntax(r2.clone()), "resultado de antes de religar recusado (mesmo o mais novo deles)");
    assert!(d.syntax_spans().is_empty());
    // Pedido novo, trabalhador novo: aceito, e o primeiro parse é do zero (reset).
    let mut h2 = Highlighter::new(SyntaxLanguage::Rust);
    let fresh_req = d.syntax_request(0, u64::MAX, 0).unwrap();
    assert!(fresh_req.seq_for_tests() > r2.seq, "a numeração continua depois de religar");
    let r3 = h2.process(&fresh_req).unwrap();
    assert!(d.accept_syntax(r3.clone()));
    let (full, _) = fresh(&text(&d));
    assert_eq!(r3.spans, full.spans, "depois de religar, o resultado é o de um parse do zero");
    // Desligar: nada é aceito nem pedido; religar de novo continua recusando os velhos.
    let before_off = d.syntax_request(0, u64::MAX, 0).unwrap();
    d.disable_syntax();
    assert!(before_off.is_superseded());
    assert!(d.syntax_request(0, 10, 0).is_none() && d.highlight_mode().is_none());
    let r4 = force(&before_off);
    assert!(!d.accept_syntax(r4.clone()), "desligado: nenhum resultado é aceito");
    d.enable_syntax(SyntaxLanguage::Rust);
    assert!(!d.accept_syntax(r4), "religado: o resultado de antes de desligar continua recusado");
    assert!(!d.accept_syntax(r3), "religado: resultado já exibido antes também é recusado");
    let r5 = Highlighter::new(SyntaxLanguage::Rust).process(&d.syntax_request(0, u64::MAX, 0).unwrap()).unwrap();
    assert!(d.accept_syntax(r5));
}
