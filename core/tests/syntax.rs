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

use orka_core::syntax::{COMPLETE_LIMIT_BYTES, HighlightMode, Highlighter, Style, StyleSpan, SyntaxLanguage, SyntaxResult};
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
    let req = d.syntax_request(0, u64::MAX).unwrap();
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
        // Alterna entre highlighter reaproveitado (pedido com reset) e documento novo.
        let mut d = doc_with(&t);
        let req = d.syntax_request(0, u64::MAX).unwrap();
        let r = if rng.below(2) == 0 { h.process(&req) } else { Highlighter::new(SyntaxLanguage::Rust).process(&req) }.unwrap();
        worst = worst.max(start.elapsed());
        check_spans(&r.spans, &t);
        assert!(d.accept_syntax(r) || d.highlight_mode() != Some(HighlightMode::Complete));
        cases += 1;
    }
    assert!(worst < Duration::from_secs(2), "pior parse {worst:?}");
    println!("aleatórias e mutadas: {cases} entradas em {secs} s, pior parse {worst:?}");
}

#[test]
fn modos_tamanho_e_histerese() {
    let line = "let x: u32 = 1; // comentário\n";
    let big = line.repeat(COMPLETE_LIMIT_BYTES / line.len() + 1000);
    assert!(big.len() > COMPLETE_LIMIT_BYTES);
    let mut d = doc_with(&big);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let r = highlight_all(&mut d, &mut h);
    assert_eq!(r.mode, HighlightMode::OffTooLarge);
    assert!(r.spans.is_empty());
    assert_eq!(d.highlight_mode(), Some(HighlightMode::OffTooLarge));
    // Abaixo do limite, mas dentro da histerese: continua desligado.
    let cut = big.len() - (COMPLETE_LIMIT_BYTES / 20);
    d.edit(cut as u64..big.len() as u64, "").unwrap();
    assert!(d.bytes().len() < COMPLETE_LIMIT_BYTES);
    assert_eq!(highlight_all(&mut d, &mut h).mode, HighlightMode::OffTooLarge);
    // Abaixo de 90%: volta ao modo completo, com parse do zero.
    let len = d.bytes().len();
    d.edit((COMPLETE_LIMIT_BYTES * 8 / 10) as u64..len as u64, "").unwrap();
    let r = highlight_all(&mut d, &mut h);
    assert_eq!(r.mode, HighlightMode::Complete);
    assert!(!r.spans.is_empty());
    // Cresce até acima de 110%: desliga de novo.
    let len = d.bytes().len() as u64;
    d.edit(len..len, &line.repeat(COMPLETE_LIMIT_BYTES * 4 / 10 / line.len())).unwrap();
    assert_eq!(highlight_all(&mut d, &mut h).mode, HighlightMode::OffTooLarge);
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
    let first = d.syntax_request(0, u64::MAX).unwrap();
    d.edit(0..0, "// x\n").unwrap();
    let second = d.syntax_request(0, u64::MAX).unwrap();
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
    let req = d.syntax_request(0, u64::MAX).unwrap();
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
    let req = d.syntax_request(1, 1).unwrap();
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
        reqs.push(d.syntax_request(0, u64::MAX).unwrap());
    }
    // Mais pedidos superados que o limite: o terceiro seguido é processado mesmo assim.
    let mut more = Vec::new();
    for i in 0..3u64 {
        d.edit(i..i, "y").unwrap();
        more.push(d.syntax_request(0, u64::MAX).unwrap());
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
    SyntaxResult { revision, seq, range, spans, mode: HighlightMode::Complete, has_error, parse_time: Duration::ZERO, query_time: Duration::ZERO }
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
        d.syntax_request(0, 1).unwrap();
        seq += 1;
        assert!(!d.accept_syntax(manual(seq, rev, 0..t.len(), Vec::new(), true)));
        assert_eq!(d.syntax_spans(), good.spans);
    }
    // Na quarta, desiste da proteção.
    d.syntax_request(0, 1).unwrap();
    seq += 1;
    assert!(d.accept_syntax(manual(seq, rev, 0..t.len(), Vec::new(), true)));
    assert!(d.syntax_spans().is_empty());
    // Sem erro na árvore, a perda é legítima e é aplicada logo.
    let mut d = doc_with(t);
    highlight_all(&mut d, &mut h);
    d.syntax_request(0, 1).unwrap();
    d.syntax_request(0, 1).unwrap();
    assert!(d.accept_syntax(manual(3, rev, 0..t.len(), Vec::new(), false)));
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
}

#[test]
fn documento_sem_destaque_nao_registra_nada() {
    let mut d = Document::new_untitled();
    d.replace_selection("fn main() {}").unwrap();
    assert!(d.syntax_request(0, 10).is_none());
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
        let req = d.syntax_request(0, 80).unwrap();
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
            let req = d.syntax_request(mid_line.saturating_sub(40), 120).unwrap();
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

