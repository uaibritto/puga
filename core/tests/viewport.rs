//! Testes do E2 (bloco 2): leitura por viewport no núcleo.

mod common;

use std::time::{Duration, Instant};

use common::TempDir;
use orka_core::{Document, ViewportError};

fn doc(d: &TempDir, bytes: &[u8]) -> Document {
    Document::open(&d.file("v.txt", bytes)).unwrap()
}

/// Linhas exibidas esperadas: divide em `\n`, tira o `\r` que precede o `\n`.
fn expected_lines(s: &str) -> Vec<String> {
    let parts: Vec<&str> = s.split('\n').collect();
    let n = parts.len();
    parts.iter().enumerate().map(|(i, p)| if i + 1 < n { p.strip_suffix('\r').unwrap_or(p).to_string() } else { p.to_string() }).collect()
}

fn delivered(doc: &Document, first: u64, count: u32, limit: u32) -> Vec<String> {
    let v = doc.viewport(first, count, limit).unwrap();
    v.lines.iter().map(|l| String::from_utf8(v.text[l.text_start as usize..(l.text_start + l.text_len) as usize].to_vec()).unwrap()).collect()
}

const CASES: &[&str] = &["", "a", "a\n", "a\nb", "linha 1\r\nlinha 2\r\n", "a\nb\r\nc\rd", "\n\n", "\r", "x\r\n", "ação 漢字 🎉\r\n𐐀 é\n"];

#[test]
fn linhas_exibidas_e_integridade() {
    let d = TempDir::new("vp1");
    for case in CASES {
        let doc = doc(&d, case.as_bytes());
        let want = expected_lines(case);
        assert_eq!(doc.display_line_count(), want.len() as u64, "{case:?}");
        assert_eq!(delivered(&doc, 0, 1000, 1 << 20), want, "{case:?}");
        let v = doc.viewport(0, 1000, 1 << 20).unwrap();
        for (l, w) in v.lines.iter().zip(&want) {
            assert_eq!(l.byte_len, w.len() as u64, "{case:?}");
            assert_eq!(l.utf16_len, w.encode_utf16().count() as u64, "{case:?}");
            assert!(!l.truncated);
        }
        // O documento não muda: os bytes continuam os originais.
        assert_eq!(doc.bytes(), case.as_bytes(), "{case:?}");
    }
}

#[test]
fn cr_isolado_preservado() {
    let d = TempDir::new("vp2");
    let doc = doc(&d, b"a\rb\nc\r");
    assert_eq!(delivered(&doc, 0, 10, 1 << 20), vec!["a\rb", "c\r"]);
}

#[test]
fn janela_no_meio_e_fora_do_intervalo() {
    let d = TempDir::new("vp3");
    let text: String = (0..100).map(|i| format!("linha {i}\n")).collect();
    let doc = doc(&d, text.as_bytes());
    assert_eq!(doc.display_line_count(), 101);
    assert_eq!(delivered(&doc, 40, 3, 1 << 20), vec!["linha 40", "linha 41", "linha 42"]);
    assert_eq!(delivered(&doc, 99, 10, 1 << 20), vec!["linha 99", ""]);
    assert!(delivered(&doc, 101, 10, 1 << 20).is_empty());
    assert_eq!(doc.viewport(102, 1, 10).err(), Some(ViewportError::LineOutOfRange { line: 102, total: 101 }));
}

/// O corte termina num ponto onde o próximo caractere não se junta ao anterior.
fn assert_cluster_safe(full: &str, cut: usize) {
    let rest = &full[cut..];
    let next = rest.chars().next();
    let prev = full[..cut].chars().next_back();
    if let Some(n) = next {
        let joining = matches!(n as u32, 0x0300..=0x036F | 0x200D | 0xFE0F | 0x1F3FB..=0x1F3FF) || prev == Some('\u{200D}');
        assert!(!joining, "corte divide cluster em {cut}: {:?}|{:?}", &full[cut.saturating_sub(8)..cut], &rest[..rest.len().min(8)]);
    }
}

#[test]
fn limites_nao_dividem_caracteres_compostos() {
    let d = TempDir::new("vp4");
    let units = ["e\u{301}", "👨\u{200D}👩\u{200D}👧", "👍\u{1F3FD}", "🇧🇷🇵🇹", "❤\u{FE0F}", "漢", "a"];
    for unit in units {
        let line: String = unit.repeat(300);
        let doc = doc(&d, line.as_bytes());
        for limit in 1..=40u32 {
            let v = doc.viewport(0, 1, limit).unwrap();
            let got = std::str::from_utf8(&v.text).expect("UTF-8 válido");
            assert!(line.starts_with(got));
            assert_cluster_safe(&line, got.len());
            if unit.starts_with('🇧') {
                assert_eq!(got.chars().count() % 2, 0, "bandeira cortada ao meio com limite {limit}");
            }
            assert!(v.lines[0].truncated);
        }
    }
}

#[test]
fn trechos_de_linha_longa_reconstroem_a_linha() {
    let d = TempDir::new("vp5");
    let line: String = "abc ação 漢字 👨\u{200D}👩\u{200D}👧 e\u{301} 🇧🇷 ".repeat(5000);
    let doc = doc(&d, format!("antes\n{line}\ndepois").as_bytes());
    let mut start = 0u64;
    let mut rebuilt = Vec::new();
    let mut slices = 0;
    loop {
        let s = doc.line_slice(1, start, 4096).unwrap();
        let piece = std::str::from_utf8(&s.text).expect("trecho UTF-8 válido");
        assert_cluster_safe(&line, start as usize + piece.len());
        rebuilt.extend_from_slice(&s.text);
        start += s.text.len() as u64;
        slices += 1;
        if !s.truncated {
            break;
        }
    }
    assert_eq!(rebuilt, line.as_bytes(), "trechos concatenados = linha original");
    assert!(slices > 10);
    // Viewport com a linha longa: entrega só o limite, informa os tamanhos totais.
    let v = doc.viewport(0, 3, 4096).unwrap();
    assert!(v.lines[1].truncated && v.lines[1].text_len as usize <= 4096 + 32);
    assert_eq!(v.lines[1].byte_len, line.len() as u64);
    assert_eq!(v.lines[1].utf16_len, line.encode_utf16().count() as u64);
    // Offsets inválidos.
    let mid = line.find('ç').unwrap() as u64 + 1; // meio do 'ç'
    assert_eq!(doc.line_slice(1, mid, 10).err(), Some(ViewportError::BadOffset { line: 1, offset: mid }));
    assert!(matches!(doc.line_slice(9, 0, 10), Err(ViewportError::LineOutOfRange { .. })));
}

#[test]
fn custo_proporcional_ao_pedido() {
    let d = TempDir::new("vp6");
    let text = "x".repeat(10_000) + "\n";
    let doc = doc(&d, text.repeat(500).as_bytes());
    let v = doc.viewport(100, 50, 256).unwrap();
    assert_eq!(v.lines.len(), 50);
    assert!(v.text.len() <= 50 * 256, "entregou {} bytes", v.text.len());
}

#[test]
fn indices_utf16_por_linha() {
    let d = TempDir::new("vp7");
    for case in CASES {
        let doc = doc(&d, case.as_bytes());
        assert_eq!(doc.utf16_len(), case.encode_utf16().count() as u64, "{case:?}");
        // Inícios esperados: posição UTF-16 logo depois de cada "\n".
        let mut starts = vec![0u64];
        let mut u = 0u64;
        for c in case.chars() {
            u += c.len_utf16() as u64;
            if c == '\n' {
                starts.push(u);
            }
        }
        for (line, &start) in starts.iter().enumerate() {
            assert_eq!(doc.line_utf16_start(line as u64).unwrap(), start, "{case:?} linha {line}");
            assert_eq!(doc.line_of_utf16(start), line as u64, "{case:?} índice {start}");
        }
        assert!(doc.line_utf16_start(starts.len() as u64).is_err());
        // Índice no meio de um par de surrogates ou além do fim: sem pânico.
        for i in 0..=doc.utf16_len() + 3 {
            let l = doc.line_of_utf16(i);
            assert!(l < doc.display_line_count());
        }
    }
}

// ───────────── medições (release) ─────────────

fn pct(mut v: Vec<Duration>) -> (Duration, Duration, Duration) {
    v.sort();
    let at = |p: f64| v[((p * v.len() as f64).ceil() as usize).saturating_sub(1).min(v.len() - 1)];
    (at(0.50), at(0.95), *v.last().unwrap())
}

fn measure(mut f: impl FnMut(), n: usize) -> (Duration, Duration, Duration) {
    for _ in 0..20 {
        f();
    }
    let mut v = Vec::with_capacity(n);
    for _ in 0..n {
        let t = Instant::now();
        f();
        v.push(t.elapsed());
    }
    pct(v)
}

#[test]
#[ignore = "medições; rodar em release com --ignored --nocapture"]
fn medicoes_viewport() {
    let d = TempDir::new("vp-med");
    let line = "    let ação = \"漢字 🎉\"; // comentário com texto\r\n";
    for (label, mib) in [("1 MiB", 1usize), ("100 MiB", 100)] {
        let mut s = String::with_capacity(mib << 20);
        while s.len() + line.len() <= mib << 20 {
            s.push_str(line);
        }
        let p = d.file(&format!("m{mib}.txt"), s.as_bytes());
        let t = Instant::now();
        let doc = Document::open(&p).unwrap();
        let open = t.elapsed();
        let total = doc.display_line_count();
        println!("{label}: abrir {open:?}; {total} linhas");
        for (pos, first) in [("início", 0), ("meio", total / 2), ("fim", total.saturating_sub(60))] {
            let (p50, p95, max) = measure(|| { std::hint::black_box(doc.viewport(first, 60, 16 * 1024).unwrap()); }, 500);
            println!("  viewport 60 linhas, {pos}: p50 {p50:?}, p95 {p95:?}, máx {max:?}");
        }
    }
    // Linha de 100 mil caracteres (sem quebras), com conteúdo misto.
    let unit = "abc ação 漢字 🎉 e\u{301} ";
    let mut long = String::new();
    while long.chars().count() < 100_000 {
        long.push_str(unit);
    }
    let p = d.file("longa.txt", format!("antes\n{long}\ndepois\n").as_bytes());
    let doc = Document::open(&p).unwrap();
    let (p50, p95, max) = measure(|| { std::hint::black_box(doc.viewport(0, 3, 16 * 1024).unwrap()); }, 500);
    println!("linha de {} caracteres ({} bytes): viewport com a linha: p50 {p50:?}, p95 {p95:?}, máx {max:?}", long.chars().count(), long.len());
    let len = long.len() as u64;
    for (pos, frac) in [("início", 0.0), ("meio", 0.5), ("fim", 0.98)] {
        let mut start = (len as f64 * frac) as u64;
        while !long.is_char_boundary(start as usize) {
            start -= 1;
        }
        let (p50, p95, max) = measure(|| { std::hint::black_box(doc.line_slice(1, start, 4096).unwrap()); }, 500);
        println!("  trecho de 4 KiB, {pos}: p50 {p50:?}, p95 {p95:?}, máx {max:?}");
    }
}
