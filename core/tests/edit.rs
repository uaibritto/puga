//! Testes do E1 (bloco 3): núcleo de edição.

mod common;

use std::fs;
use std::time::{Duration, Instant};

use common::TempDir;
use orka_core::{Document, EditError, SaveError, Selection};

/// Gerador determinístico (xorshift64), sem dependências.
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: u64) -> u64 {
        if n == 0 { 0 } else { self.next() % n }
    }
}

/// Offset aleatório num limite de caractere de `s`.
fn boundary(rng: &mut Rng, s: &str) -> u64 {
    let mut i = rng.below(s.len() as u64 + 1) as usize;
    while !s.is_char_boundary(i) {
        i -= 1;
    }
    i as u64
}

const PIECES: &[&str] = &["a", "ç", "漢", "🎉", "\r\n", "\n", "👨\u{200D}👩\u{200D}👧", "", "abc\ndef", "e\u{301}", "\r", "\t"];

/// Estado esperado de uma unidade do histórico.
#[derive(Clone, Debug, PartialEq)]
struct State {
    text: String,
    /// Seleção depois da unidade (refazer) e antes dela (desfazer).
    sel: Selection,
    before: Selection,
}

#[test]
fn diferencial_10_mil_operacoes() {
    for (seed, initial, bom) in [(7u64, "linha 1\r\nação 漢字 🎉\nfim", false), (99, "", true), (12345, "x\n\n\ny", false)] {
        let d = TempDir::new("e1-dif");
        let mut file_bytes = if bom { b"\xEF\xBB\xBF".to_vec() } else { Vec::new() };
        file_bytes.extend_from_slice(initial.as_bytes());
        let path = d.file("doc.txt", &file_bytes);
        let mut doc = Document::open(&path).unwrap();
        let mut rng = Rng(seed);
        // Histórico do modelo: estados e posição atual; o estado salvo.
        let mut history = vec![State { text: initial.to_string(), sel: Selection::default(), before: Selection::default() }];
        let mut pos = 0usize;
        let mut saved = 0usize;
        let mut sel = Selection::default();
        let mut text = initial.to_string();
        let mut saves = 0;
        for step in 0..10_000 {
            match rng.below(100) {
                0..=54 => {
                    // Edição simples.
                    let before = sel;
                    let a = boundary(&mut rng, &text);
                    let b = boundary(&mut rng, &text);
                    let (s, e) = (a.min(b), a.max(b));
                    let piece = PIECES[rng.below(PIECES.len() as u64) as usize];
                    let r = doc.edit(s..e, piece).unwrap();
                    assert_eq!((r.start, r.removed_len, r.inserted_len), (s, e - s, piece.len() as u64));
                    assert_eq!(r.removed_line_breaks, text[s as usize..e as usize].matches('\n').count() as u64);
                    text.replace_range(s as usize..e as usize, piece);
                    sel = Selection::caret(s + piece.len() as u64);
                    // O estado salvo que estava na área de refazer deixa de existir.
                    if saved > pos { saved = usize::MAX; }
                    history.truncate(pos + 1);
                    history.push(State { text: text.clone(), sel, before });
                    pos += 1;
                }
                55..=64 => {
                    // Grupo com 1 a 3 edições na seleção.
                    let before = sel;
                    doc.begin_undo_group();
                    let n = 1 + rng.below(3);
                    for _ in 0..n {
                        let a = boundary(&mut rng, &text);
                        let b = boundary(&mut rng, &text);
                        doc.set_selection(a, b).unwrap();
                        sel = Selection { anchor: a, head: b };
                        let piece = PIECES[rng.below(PIECES.len() as u64) as usize];
                        doc.replace_selection(piece).unwrap();
                        let r = sel.range();
                        text.replace_range(r.start as usize..r.end as usize, piece);
                        sel = Selection::caret(r.start + piece.len() as u64);
                    }
                    doc.end_undo_group();
                    // O estado salvo que estava na área de refazer deixa de existir.
                    if saved > pos { saved = usize::MAX; }
                    history.truncate(pos + 1);
                    history.push(State { text: text.clone(), sel, before });
                    pos += 1;
                }
                65..=79 => {
                    let r = doc.undo();
                    if pos > 0 {
                        assert!(r.is_some());
                        // Desfazer restaura a seleção de antes da unidade.
                        sel = history[pos].before;
                        pos -= 1;
                        text = history[pos].text.clone();
                    } else {
                        assert!(r.is_none(), "passo {step}: nada a desfazer");
                    }
                }
                80..=91 => {
                    let r = doc.redo();
                    if pos + 1 < history.len() {
                        assert!(r.is_some());
                        pos += 1;
                        text = history[pos].text.clone();
                        sel = history[pos].sel;
                        assert_eq!(doc.selection(), sel, "passo {step}: seleção depois de refazer");
                    } else {
                        assert!(r.is_none(), "passo {step}: nada a refazer");
                    }
                }
                92..=97 => {
                    let a = boundary(&mut rng, &text);
                    let b = boundary(&mut rng, &text);
                    doc.set_selection(a, b).unwrap();
                    sel = Selection { anchor: a, head: b };
                }
                _ => {
                    // Salvar e reabrir: o arquivo tem o BOM e o texto exatos.
                    doc.save().unwrap();
                    saved = pos;
                    saves += 1;
                    let mut want = if bom { b"\xEF\xBB\xBF".to_vec() } else { Vec::new() };
                    want.extend_from_slice(text.as_bytes());
                    assert_eq!(fs::read(&path).unwrap(), want, "passo {step}: arquivo salvo");
                    assert_eq!(Document::open(&path).unwrap().bytes(), want);
                }
            }
            let mut want = if bom { b"\xEF\xBB\xBF".to_vec() } else { Vec::new() };
            want.extend_from_slice(text.as_bytes());
            assert_eq!(doc.bytes(), want, "passo {step}: bytes");
            assert_eq!(doc.selection(), sel, "passo {step}: seleção");
            assert_eq!(doc.is_modified(), pos != saved, "passo {step}: modificado");
            assert_eq!(doc.display_line_count(), text.matches('\n').count() as u64 + 1, "passo {step}: linhas");
        }
        assert!(saves > 10, "salvamentos exercitados: {saves}");
        println!("semente {seed}: 10 mil operações, {saves} salvamentos, {} unidades no histórico, posição {pos}", history.len());
    }
}

#[test]
fn edicoes_invalidas_nao_mudam_nada() {
    let d = TempDir::new("e1-inv");
    let mut doc = Document::open(&d.file("f.txt", "ação".as_bytes())).unwrap();
    doc.set_selection(1, 1).unwrap();
    let (bytes, rev, sel) = (doc.bytes(), doc.revision(), doc.selection());
    assert_eq!(doc.edit(0..99, "x").err(), Some(EditError::OutOfBounds { offset: 99, len: 6 }));
    assert_eq!(doc.edit(2..2, "x").err(), Some(EditError::NotCharBoundary { offset: 2 }));
    // Intervalo invertido de propósito: o núcleo precisa recusá-lo.
    #[allow(clippy::reversed_empty_ranges)]
    let inverted = 3..1;
    assert_eq!(doc.edit(inverted, "x").err(), Some(EditError::InvalidRange { start: 3, end: 1 }));
    assert_eq!(doc.set_selection(0, 2).err(), Some(EditError::NotCharBoundary { offset: 2 }));
    assert_eq!((doc.bytes(), doc.revision(), doc.selection()), (bytes, rev, sel));
    assert!(!doc.is_modified() && !doc.can_undo());
}

#[test]
fn resultado_informa_linhas_afetadas() {
    let d = TempDir::new("e1-res");
    let mut doc = Document::open(&d.file("f.txt", b"l1\nl2\nl3\n")).unwrap();
    let r = doc.edit(4..4, "a\nb\nc").unwrap(); // na linha 2 (índice 1)
    assert_eq!((r.first_line, r.removed_line_breaks, r.inserted_line_breaks), (1, 0, 2));
    let r = doc.edit(0..6, "").unwrap(); // apaga "l1\nl2\n"... até o meio
    assert_eq!((r.first_line, r.removed_line_breaks), (0, 2));
    assert!(r.revision > 1);
}

#[test]
fn salvar_desfazer_e_alteracao_externa() {
    let d = TempDir::new("e1-save");
    let path = d.file("f.txt", b"\xEF\xBB\xBFabc\r\n");
    let mut doc = Document::open(&path).unwrap();
    assert!(!doc.is_modified());
    doc.edit(3..3, "d").unwrap();
    assert!(doc.is_modified());
    doc.save().unwrap();
    assert!(!doc.is_modified());
    assert_eq!(fs::read(&path).unwrap(), b"\xEF\xBB\xBFabcd\r\n");
    doc.undo().unwrap();
    assert!(doc.is_modified(), "desfazer depois de salvar volta a modificado");
    doc.redo().unwrap();
    assert!(!doc.is_modified(), "refazer até o ponto salvo volta a não modificado");
    // Grupo aberto e vazio não conta como modificação.
    doc.begin_undo_group();
    assert!(!doc.is_modified());
    doc.end_undo_group();
    // Alteração externa continua protegida depois de editar.
    doc.edit(0..0, "x").unwrap();
    fs::write(&path, b"mudou fora\n").unwrap();
    assert!(matches!(doc.save(), Err(SaveError::ExternallyModified { .. })));
    assert_eq!(fs::read(&path).unwrap(), b"mudou fora\n");
}

#[test]
fn viewport_acompanha_a_edicao() {
    let d = TempDir::new("e1-vp");
    let mut doc = Document::open(&d.file("f.txt", b"um\ndois\n")).unwrap();
    doc.edit(3..3, "novo\r\n").unwrap();
    assert_eq!(doc.display_line_count(), 4);
    let v = doc.viewport(0, 10, 1024).unwrap();
    let lines: Vec<&str> = v.lines.iter().map(|l| std::str::from_utf8(&v.text[l.text_start as usize..(l.text_start + l.text_len) as usize]).unwrap()).collect();
    assert_eq!(lines, vec!["um", "novo", "dois", ""]);
}

// ───────────── medições (release) ─────────────

fn pct(mut v: Vec<Duration>) -> String {
    v.sort();
    let at = |p: f64| v[((p * v.len() as f64).ceil() as usize).saturating_sub(1).min(v.len() - 1)];
    format!("p50 {:?}, p95 {:?}, máx {:?}", at(0.5), at(0.95), v.last().unwrap())
}

#[test]
#[ignore = "medições; rodar em release com --ignored --nocapture"]
fn medicoes_edicao() {
    let d = TempDir::new("e1-med");
    let line = "    let ação = \"漢字 🎉\"; // comentário com texto\r\n";
    let paste = "colado ação 漢字 🎉\n".repeat(50); // ~1 KiB
    for (label, mib) in [("1 MiB", 1usize), ("100 MiB", 100)] {
        let mut s = String::with_capacity(mib << 20);
        while s.len() + line.len() <= mib << 20 {
            s.push_str(line);
        }
        let mut doc = Document::open(&d.file(&format!("m{mib}.txt"), s.as_bytes())).unwrap();
        let len = s.len() as u64;
        for (pos, at) in [("início", 0u64), ("meio", (len / 2) / line.len() as u64 * line.len() as u64), ("fim", len)] {
            let (mut ins, mut del) = (Vec::new(), Vec::new());
            for _ in 0..1000 {
                let t = Instant::now();
                doc.edit(at..at, "x").unwrap();
                ins.push(t.elapsed());
                let t = Instant::now();
                doc.edit(at..at + 1, "").unwrap();
                del.push(t.elapsed());
            }
            println!("{label}, {pos}: inserir 1 caractere {}; apagar 1 caractere {}", pct(ins), pct(del));
        }
        let at = (len / 2) / line.len() as u64 * line.len() as u64;
        let (mut paste_t, mut undo_t, mut redo_t) = (Vec::new(), Vec::new(), Vec::new());
        for _ in 0..300 {
            doc.set_selection(at, at).unwrap();
            let t = Instant::now();
            doc.replace_selection(&paste).unwrap();
            paste_t.push(t.elapsed());
            let t = Instant::now();
            doc.undo().unwrap();
            undo_t.push(t.elapsed());
            let t = Instant::now();
            doc.redo().unwrap();
            redo_t.push(t.elapsed());
            doc.undo().unwrap();
        }
        println!("{label}: colar 1 KiB {}; desfazer {}; refazer {}", pct(paste_t), pct(undo_t), pct(redo_t));
    }
}
