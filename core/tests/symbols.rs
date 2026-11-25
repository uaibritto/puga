//! Símbolos do documento (bloco 7, N1): definições de um arquivo Rust, em ordem, com
//! hierarquia, sem duplicatas, com nomes e posições exatos; só no modo completo; código
//! malformado e entradas aleatórias sem pânico.

use std::time::{Duration, Instant};

use orka_core::Document;
use orka_core::symbols::{Symbol, SymbolKind};
use orka_core::syntax::{COMPLETE_LIMIT_BYTES, HighlightBudget, HighlightMode, Highlighter, SyntaxLanguage, SyntaxResult};

fn doc_with(text: &str) -> Document {
    let mut d = Document::new_untitled();
    d.replace_selection(text).unwrap();
    d.set_selection(0, 0).unwrap();
    d.enable_syntax(SyntaxLanguage::Rust);
    d
}

/// Pede os símbolos do documento inteiro e processa.
/// Pede os símbolos do documento inteiro e processa. Confere sempre que a extração do
/// produto (percurso da árvore) = a consulta oficial de símbolos.
fn symbols_with(d: &mut Document, h: &mut Highlighter) -> SyntaxResult {
    let len = d.bytes().len();
    let req = d.symbols_request(0..len, 0..len).unwrap();
    let r = h.process(&req).expect("pedido de símbolos nunca é agrupado");
    if let Some(got) = &r.symbols {
        let reference = h.reference_symbols(&req).expect("árvore do modo completo");
        assert_eq!(got, &reference, "percurso diferente da consulta oficial");
        count_comparison();
    }
    d.accept_syntax(r.clone());
    r
}

static COMPARISONS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
fn count_comparison() {
    COMPARISONS.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
}

fn symbols_of(text: &str) -> Vec<Symbol> {
    let mut d = doc_with(text);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    symbols_with(&mut d, &mut h).symbols.expect("modo completo")
}

/// (tipo, nível, rótulo) de cada símbolo.
fn outline(s: &[Symbol]) -> Vec<(SymbolKind, u32, String)> {
    s.iter().map(|x| (x.kind, x.depth, x.label.clone())).collect()
}

use SymbolKind::*;

#[test]
fn referencia_tipos_hierarquia_e_ordem() {
    let t = r#"//! Exemplo
use std::fmt;

/// Um ponto.
#[derive(Debug)]
pub struct Ponto { x: f64, y: f64 }

enum Cor { Vermelho, Azul }
union Bits { i: u32, f: f32 }
type Par = (u8, u8);

impl Ponto {
    pub fn novo(x: f64, y: f64) -> Self { Ponto { x, y } }
    fn norma(&self) -> f64 {
        fn quadrado(v: f64) -> f64 { v * v }
        (quadrado(self.x) + quadrado(self.y)).sqrt()
    }
}

impl fmt::Display for Ponto {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result { write!(f, "({}, {})", self.x, self.y) }
}

impl<T: Clone> From<T> for Embrulho<T> {
    fn from(v: T) -> Self { Embrulho(v) }
}

pub trait Forma {
    fn area(&self) -> f64;
    fn descricao(&self) -> String { String::from("forma") }
}

mod interno {
    pub fn ajuda() {}
    pub mod fundo { pub struct Item; }
}

macro_rules! dobro { ($e:expr) => { $e * 2 }; }

fn main() {
    let p = Ponto::novo(1.0, 2.0);
    println!("{}", p.norma());
}
"#;
    let got = outline(&symbols_of(t));
    let want: Vec<(SymbolKind, u32, String)> = vec![
        (Struct, 0, "Ponto"),
        (Enum, 0, "Cor"),
        (Union, 0, "Bits"),
        (TypeAlias, 0, "Par"),
        (Impl, 0, "impl Ponto"),
        (Method, 1, "novo"),
        (Method, 1, "norma"),
        (Function, 2, "quadrado"),
        (Impl, 0, "impl fmt::Display for Ponto"),
        (Method, 1, "fmt"),
        (Impl, 0, "impl From<T> for Embrulho<T>"),
        (Method, 1, "from"),
        (Trait, 0, "Forma"),
        // `fn area(&self) -> f64;` (assinatura sem corpo) não é capturada pela consulta
        // oficial: limitação registrada.
        (Method, 1, "descricao"),
        (Module, 0, "interno"),
        (Function, 1, "ajuda"), // função de um `mod` em linha: não é método
        (Module, 1, "fundo"),
        (Struct, 2, "Item"),
        (Macro, 0, "dobro"),
        (Function, 0, "main"),
    ]
    .into_iter()
    .map(|(k, d, l)| (k, d, l.to_string()))
    .collect();
    assert_eq!(got, want);
}

#[test]
fn sem_duplicatas() {
    // A consulta oficial casa um método duas vezes (como método e como função).
    let s = symbols_of("impl A { fn um() {} fn dois() {} }\ntrait B { fn tres() {} }\n");
    assert_eq!(outline(&s).iter().filter(|x| x.2 == "um").count(), 1);
    assert_eq!(s.len(), 5);
    let mut ranges: Vec<_> = s.iter().map(|x| (x.range.clone(), x.kind)).collect();
    ranges.dedup();
    assert_eq!(ranges.len(), s.len());
}

#[test]
fn nomes_unicode_e_posicoes_exatas() {
    let t = "// ação\r\nfn ação() {}\r\nstruct Ponto日本 { é: u8 }\r\n\tfn 🙂x() {}\r\nimpl Ponto日本 {\r\n\tfn café(&self) {}\r\n}\r\n";
    let s = symbols_of(t);
    // Rust aceita identificadores Unicode; emoji não é identificador válido, mas o que
    // a gramática reconhecer aparece, sem pânico.
    for x in &s {
        assert!(t.is_char_boundary(x.name_range.start) && t.is_char_boundary(x.name_range.end));
        assert!(x.range.start <= x.name_range.start && x.name_range.end <= x.range.end);
        if x.kind != Impl {
            assert_eq!(&t[x.name_range.clone()], x.label, "nome = texto na posição do nome");
        }
    }
    let labels: Vec<_> = s.iter().map(|x| x.label.as_str()).collect();
    assert!(labels.contains(&"ação") && labels.contains(&"Ponto日本") && labels.contains(&"café"), "{labels:?}");
    let cafe = s.iter().find(|x| x.label == "café").unwrap();
    assert_eq!((cafe.kind, cafe.depth), (Method, 1));
    assert_eq!(&t[cafe.name_range.clone()], "café");
}

#[test]
fn rotulos_numa_linha_e_limitados() {
    let long = "A".repeat(500);
    let t = format!("impl<T>\n  Mostra\n  for\n  Coisa<\n    T\n  > {{ fn f() {{}} }}\nstruct {long};\n");
    let s = symbols_of(&t);
    assert_eq!(s[0].label, "impl Mostra for Coisa< T >");
    let big = s.iter().find(|x| x.kind == Struct).unwrap();
    assert!(big.label.chars().count() <= 201 && big.label.ends_with('…'));
}

#[test]
fn arquivo_sem_simbolos_e_vazio() {
    assert!(symbols_of("").is_empty());
    assert!(symbols_of("// só comentário\nlet x = 1;\n").is_empty());
}

#[test]
fn so_no_modo_completo() {
    let t = "fn a() {}\n".repeat(2_000);
    // Janela (orçamento injetado): sem lista, para não apresentar uma lista parcial.
    let mut d = doc_with(&t);
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { complete_limit: 1_000, ..HighlightBudget::default() });
    let r = symbols_with(&mut d, &mut h);
    assert!(r.mode == HighlightMode::WindowTooLarge && r.symbols.is_none() && r.symbols_requested);
    // Desligado por tamanho.
    let mut h = Highlighter::with_budget(SyntaxLanguage::Rust, HighlightBudget { complete_limit: 1_000, window_limit: 2_000, ..HighlightBudget::default() });
    let r = symbols_with(&mut d, &mut h);
    assert!(r.mode == HighlightMode::OffTooLarge && r.symbols.is_none());
    // Texto não reconhecido.
    let mut d = doc_with(&"@@ ## $$ ".repeat(500));
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let r = symbols_with(&mut d, &mut h);
    assert!(r.mode == HighlightMode::OffUnrecognized && r.symbols.is_none());
    // Completo: lista; um pedido comum não traz símbolos.
    let mut d = doc_with(&t);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    assert_eq!(symbols_with(&mut d, &mut h).symbols.unwrap().len(), 2_000);
    let len = d.bytes().len();
    let r = h.process(&d.syntax_request_bytes(0..len, 0..len).unwrap()).unwrap();
    assert!(r.symbols.is_none() && !r.symbols_requested);
}

#[test]
fn pedido_de_simbolos_nunca_e_agrupado_e_acompanha_a_revisao() {
    let mut d = doc_with("fn a() {}\nfn b() {}\n");
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    let len = d.bytes().len();
    let req = d.symbols_request(0..len, 0..len).unwrap();
    // Uma tecla depois do pedido: o pedido de símbolos fica superado, mas é processado.
    d.edit(0..0, "fn z() {}\n").unwrap();
    let later = d.syntax_request(0, 10, 0).unwrap();
    assert!(req.is_superseded());
    let r = h.process(&req).expect("não agrupado");
    assert_eq!(r.revision, req.revision());
    assert_eq!(outline(r.symbols.as_ref().unwrap()).iter().map(|x| x.2.as_str()).collect::<Vec<_>>(), ["a", "b"]);
    // A revisão do resultado é a do pedido: o app compara com a atual e pede de novo.
    assert!(r.revision < d.revision());
    // As edições do pedido seguinte continuam chegando à árvore.
    let r2 = h.process(&later).unwrap();
    assert!(r2.symbols.is_none());
    let len = d.bytes().len();
    let again = h.process(&d.symbols_request(0..len, 0..len).unwrap()).unwrap();
    assert_eq!(again.symbols.unwrap().iter().map(|x| x.label.as_str()).collect::<Vec<_>>(), ["z", "a", "b"]);
}

#[test]
fn incremental_igual_ao_parse_do_zero() {
    // Depois de edições, os símbolos da árvore incremental = os de um parse do zero.
    let base = include_str!("../src/syntax.rs");
    let mut d = doc_with(base);
    let mut h = Highlighter::new(SyntaxLanguage::Rust);
    symbols_with(&mut d, &mut h);
    let edits: [(usize, &str); 5] = [(0, "fn novo_no_topo() {}\n"), (500, "\n"), (2_000, "struct X;\n"), (10_000, "// c\n"), (20_000, "")];
    for (at, ins) in edits {
        let t = String::from_utf8(d.bytes()).unwrap();
        let mut at = at.min(t.len());
        while !t.is_char_boundary(at) {
            at -= 1;
        }
        // Começo de linha, para não quebrar a estrutura.
        let at = t[..at].rfind('\n').map_or(0, |i| i + 1) as u64;
        d.edit(at..at, ins).unwrap();
        let inc = symbols_with(&mut d, &mut h).symbols.unwrap();
        let fresh = symbols_of(&String::from_utf8(d.bytes()).unwrap());
        assert_eq!(inc, fresh);
    }
}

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

const PIECES: &[&str] = &[
    "fn ", "impl ", "trait ", "struct ", "enum ", "mod ", "macro_rules! ", "for ", "<T>", "{", "}", "(", ")", ";", "\n", "\r\n", "x", "ç", "日本", "🙂", "\"", "r#\"", "/*", "*/", "//", "'a",
    "pub ", "<", ">", "::", "#[", "]", "!", "=", "\0", " ", "\t", "union ", "type ",
];

/// Símbolos bem formados: ordenados, dentro do texto, em limites de caractere, nome
/// dentro da definição, nível coerente com a contenção.
fn check(s: &[Symbol], t: &str) {
    let mut stack: Vec<usize> = Vec::new();
    let mut last = 0;
    for x in s {
        assert!(x.range.start >= last && x.range.end <= t.len() && x.range.start <= x.range.end, "{x:?}");
        assert!(x.name_range.start >= x.range.start && x.name_range.end <= x.range.end);
        assert!(t.is_char_boundary(x.name_range.start) && t.is_char_boundary(x.name_range.end));
        assert!(!x.label.is_empty() && !x.label.contains('\n'));
        while stack.last().is_some_and(|&end| end <= x.range.start) {
            stack.pop();
        }
        assert_eq!(x.depth as usize, stack.len());
        stack.push(x.range.end);
        last = x.range.start;
    }
}

/// Entradas aleatórias e mutações de código real, com limite de tempo por extração.
/// `PUGA_SYMBOLS_FUZZ_SECS` aumenta a duração (padrão: 10 s). Não é fuzzing guiado
/// por cobertura (pendência registrada).
#[test]
fn entradas_aleatorias_e_mutadas() {
    let secs: u64 = std::env::var("PUGA_SYMBOLS_FUZZ_SECS").ok().and_then(|s| s.parse().ok()).unwrap_or(10);
    let sample = include_str!("../src/edit.rs");
    let deadline = Instant::now() + Duration::from_secs(secs);
    let mut rng = Lcg(77);
    let (mut cases, mut worst) = (0u64, Duration::ZERO);
    while Instant::now() < deadline {
        let t: String = if rng.below(2) == 0 {
            (0..rng.below(300)).map(|_| PIECES[rng.below(PIECES.len() as u64) as usize]).collect()
        } else {
            let mut t = sample.to_string();
            for _ in 0..rng.below(40) {
                let mut a = rng.below(t.len() as u64 + 1) as usize;
                while !t.is_char_boundary(a) {
                    a -= 1;
                }
                if rng.below(2) == 0 {
                    t.insert_str(a, PIECES[rng.below(PIECES.len() as u64) as usize]);
                } else {
                    let mut b = (a + rng.below(300) as usize).min(t.len());
                    while !t.is_char_boundary(b) {
                        b += 1;
                    }
                    t.replace_range(a..b, "");
                }
            }
            t
        };
        let start = Instant::now();
        let mut d = doc_with(&t);
        let mut h = Highlighter::new(SyntaxLanguage::Rust);
        let r = symbols_with(&mut d, &mut h);
        worst = worst.max(start.elapsed());
        if let Some(s) = &r.symbols {
            check(s, &t);
        }
        cases += 1;
    }
    assert!(worst < Duration::from_secs(2), "pior caso {worst:?}");
    println!("símbolos, aleatórias e mutadas: {cases} entradas em {secs} s, pior {worst:?}; comparações com a consulta oficial (todos os testes deste processo): {}", COMPARISONS.load(std::sync::atomic::Ordering::Relaxed));
}

/// Medições (rodar em release com `--ignored --nocapture`): extração com a árvore já
/// montada (o caso de uso: o destaque já está ligado quando o usuário pede a lista).
#[test]
#[ignore]
fn medicoes() {
    let corpus: String = ["edit.rs", "search.rs", "document.rs", "recovery.rs", "viewport.rs", "syntax.rs", "indent.rs", "lines.rs", "symbols.rs"]
        .iter()
        .map(|f| std::fs::read_to_string(format!("{}/src/{f}", env!("CARGO_MANIFEST_DIR"))).unwrap())
        .collect();
    for (name, size) in [("1 MiB", 1usize << 20), ("~4 MiB (perto do limite do modo completo)", COMPLETE_LIMIT_BYTES - (64 << 10))] {
        let t = corpus.repeat(size / corpus.len() + 1);
        let mut cut = size.min(t.len());
        while !t.is_char_boundary(cut) {
            cut -= 1;
        }
        // Corta no fim de uma linha, para não deixar um item pela metade.
        let cut = t[..cut].rfind('\n').map_or(cut, |i| i + 1);
        let t = &t[..cut];
        let mut d = doc_with(t);
        let mut h = Highlighter::new(SyntaxLanguage::Rust);
        // Árvore montada pelo destaque.
        let len = d.bytes().len();
        h.process(&d.syntax_request_bytes(0..len.min(4096), 0..len.min(8192)).unwrap()).unwrap();
        let mut total = Vec::new();
        let mut extract = Vec::new();
        let mut count = 0;
        for i in 0..20u64 {
            d.edit(i..i, " ").unwrap();
            let len = d.bytes().len();
            let req = d.symbols_request(0..len.min(4096), 0..len.min(8192)).unwrap();
            let s = Instant::now();
            let r = h.process(&req).unwrap();
            total.push(s.elapsed());
            extract.push(r.symbols_time);
            count = r.symbols.unwrap().len();
        }
        total.sort();
        extract.sort();
        let ms = |d: Duration| d.as_secs_f64() * 1000.0;
        println!(
            "{name}: {count} símbolos | pedido completo (reparse + destaque + símbolos) p50 {:.1} ms, máx {:.1} ms | só a extração p50 {:.1} ms, máx {:.1} ms",
            ms(total[total.len() / 2]),
            ms(*total.last().unwrap()),
            ms(extract[extract.len() / 2]),
            ms(*extract.last().unwrap())
        );
    }
}
