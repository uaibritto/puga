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

// ───────────── E2: conversões UTF-16 ↔ bytes seguras ─────────────

use orka_core::{PositionError, Rounding};

/// Referência pelo `str` do Rust: para cada índice UTF-16, o byte (ou o caractere
/// que o contém, se cair no meio de um par).
fn reference(s: &str, index: u64) -> Result<(u64, u64), ()> {
    let mut units = 0u64;
    for (b, c) in s.char_indices() {
        if units == index {
            return Ok((b as u64, b as u64));
        }
        let w = c.len_utf16() as u64;
        if index < units + w {
            return Ok((b as u64, (b + c.len_utf8()) as u64)); // dentro do par
        }
        units += w;
    }
    if units == index { Ok((s.len() as u64, s.len() as u64)) } else { Err(()) }
}

#[test]
fn conversoes_utf16_bytes_sem_panico() {
    let d = TempDir::new("e2-pos");
    let cases = [
        "", "a", "😀", "a😀b\r\nç한글\u{1100}\u{1161}\u{11A8}e\u{301}👨\u{200D}👩\u{200D}👧\n𐐀\r\n漢\n",
        "🎉🎉🎉\n🎉\n\n𝄞x\r", "linha\r\nsó ASCII\n",
    ];
    let mut long = String::new();
    while long.len() < 300_000 {
        long.push_str("abc 😀 漢 𐐀 e\u{301} ");
    }
    let long_case = format!("início\n{long}\nfim");
    for case in cases.iter().copied().chain(std::iter::once(long_case.as_str())) {
        let doc = Document::open(&d.file("p.txt", case.as_bytes())).unwrap();
        let len = case.encode_utf16().count() as u64;
        assert_eq!(doc.utf16_len(), len);
        // No caso longo, amostra; nos demais, todos os índices.
        let step = if case.len() > 100_000 { 997 } else { 1 };
        let mut i = 0;
        while i <= len + 2 {
            match reference(case, i) {
                Ok((down, up)) => {
                    assert_eq!(doc.byte_of_utf16(i, Rounding::Down), Ok(down), "índice {i}");
                    assert_eq!(doc.byte_of_utf16(i, Rounding::Up), Ok(up), "índice {i}");
                    let strict = doc.byte_of_utf16(i, Rounding::Strict);
                    if down == up {
                        assert_eq!(strict, Ok(down));
                        assert_eq!(doc.utf16_of_byte(down), i, "volta do byte {down}");
                    } else {
                        assert_eq!(strict, Err(PositionError::InsideSurrogatePair { index: i }));
                    }
                }
                Err(()) => assert_eq!(doc.byte_of_utf16(i, Rounding::Down), Err(PositionError::OutOfBounds { index: i, len })),
            }
            i += step;
        }
        // Byte no meio de um caractere UTF-8: arredonda para o início, sem pânico.
        for b in 0..=case.len().min(5000) as u64 + 3 {
            let u = doc.utf16_of_byte(b);
            assert!(u <= len);
        }
    }
}

#[test]
#[ignore = "medições; rodar em release com --ignored --nocapture"]
fn medicoes_conversao_utf16() {
    let d = TempDir::new("e2-med");
    let line = "    let ação = \"漢字 🎉\"; // comentário com texto\r\n";
    let mut s = String::new();
    while s.len() + line.len() <= 100 << 20 {
        s.push_str(line);
    }
    let doc = Document::open(&d.file("g.txt", s.as_bytes())).unwrap();
    let len = doc.utf16_len();
    for (label, idx) in [("100 MiB, início", 5u64), ("100 MiB, meio", len / 2), ("100 MiB, fim", len - 3)] {
        let mut v = Vec::new();
        for _ in 0..1000 {
            let t = Instant::now();
            std::hint::black_box(doc.byte_of_utf16(idx, Rounding::Down).unwrap());
            v.push(t.elapsed());
        }
        println!("{label}: byte_of_utf16 {}", pct(v));
    }
    let mut long = String::from("x\n");
    while long.chars().count() < 100_000 {
        long.push_str("abc 😀 漢 𐐀 ");
    }
    let doc = Document::open(&d.file("l.txt", long.as_bytes())).unwrap();
    let len = doc.utf16_len();
    for (label, idx) in [("linha de 100 mil caracteres, início", 3u64), ("meio", len / 2), ("fim", len - 1)] {
        let mut v = Vec::new();
        for _ in 0..1000 {
            let t = Instant::now();
            std::hint::black_box(doc.byte_of_utf16(idx, Rounding::Down).unwrap());
            v.push(t.elapsed());
        }
        println!("{label}: byte_of_utf16 {}", pct(v));
    }
}

// ───────────── E3: "Salvar como…" ─────────────

#[test]
fn salvar_como_depois_de_alteracao_externa() {
    let d = TempDir::new("e3-as");
    let path = d.file("orig.txt", b"\xEF\xBB\xBFlinha\r\n");
    let mut doc = Document::open(&path).unwrap();
    doc.edit(5..5, " editada").unwrap();
    fs::write(&path, b"mudou fora\n").unwrap();
    assert!(matches!(doc.save(), Err(SaveError::ExternallyModified { .. })));
    // Salvar como: o arquivo alterado fora fica intacto; o novo tem BOM e edição.
    let new_path = d.path().join("copia.txt");
    let r = doc.save_as(&new_path).unwrap();
    assert_eq!(r.durability, orka_core::Durability::Complete);
    assert_eq!(fs::read(&path).unwrap(), b"mudou fora\n");
    assert_eq!(fs::read(&new_path).unwrap(), b"\xEF\xBB\xBFlinha editada\r\n");
    assert!(!doc.is_modified());
    assert_eq!(doc.info().path, new_path);
    // Daqui em diante o documento é o arquivo novo.
    doc.edit(0..0, ">").unwrap();
    doc.save().unwrap();
    assert_eq!(fs::read(&new_path).unwrap(), b"\xEF\xBB\xBF>linha editada\r\n");
    assert_eq!(fs::read(&path).unwrap(), b"mudou fora\n");
    use std::os::unix::fs::PermissionsExt;
    assert_eq!(fs::metadata(&new_path).unwrap().permissions().mode() & 0o777, 0o644);
}

#[test]
fn salvar_como_substitui_preservando_metadados_e_recusa_pasta() {
    use std::os::unix::fs::PermissionsExt;
    let d = TempDir::new("e3-as2");
    let mut doc = Document::open(&d.file("a.txt", b"novo\n")).unwrap();
    let existing = d.file("b.txt", b"antigo\n");
    fs::set_permissions(&existing, fs::Permissions::from_mode(0o640)).unwrap();
    common::run("/usr/bin/xattr", &["-w", "dev.orka.teste", "valor", existing.to_str().unwrap()]);
    doc.save_as(&existing).unwrap();
    assert_eq!(fs::read(&existing).unwrap(), b"novo\n");
    assert_eq!(fs::metadata(&existing).unwrap().permissions().mode() & 0o777, 0o640);
    assert!(common::run("/usr/bin/xattr", &["-l", existing.to_str().unwrap()]).contains("dev.orka.teste"));
    fs::create_dir(d.path().join("pasta")).unwrap();
    assert!(matches!(doc.save_as(&d.path().join("pasta")), Err(SaveError::Io { .. })));
    assert_eq!(doc.info().path, existing, "falha não troca o arquivo do documento");
}

#[test]
fn salvar_como_com_falha_nao_deixa_temporario() {
    let d = TempDir::new("e3-as3");
    let path = d.file("a.txt", b"x\n");
    let mut doc = Document::open(&path).unwrap();
    let sys = common::TestSys::new(&[common::Fault::Rename]);
    assert!(doc.save_as_with(&sys, &d.path().join("b.txt")).is_err());
    assert_eq!(d.entries(), vec!["a.txt"], "nenhum temporário nem arquivo parcial");
    assert_eq!(doc.info().path, path);
}

// ───────────── E4: histórico (grupo ao salvar, limite de memória) ─────────────

#[test]
fn salvar_fecha_o_grupo_aberto() {
    let d = TempDir::new("e4-grp");
    let mut doc = Document::open(&d.file("f.txt", b"x")).unwrap();
    doc.begin_undo_group();
    doc.edit(1..1, "a").unwrap();
    doc.save().unwrap();
    assert!(!doc.is_modified());
    doc.edit(2..2, "b").unwrap();
    assert!(doc.is_modified(), "editar depois de salvar, mesmo com o grupo aberto antes, marca modificado");
    doc.undo().unwrap();
    assert_eq!(doc.bytes(), b"xa");
    assert!(!doc.is_modified(), "desfazer até o salvo volta a não modificado");
    doc.undo().unwrap();
    assert_eq!(doc.bytes(), b"x");
    assert!(doc.is_modified());
}

#[test]
fn limite_descarta_as_unidades_mais_antigas() {
    let d = TempDir::new("e4-lim");
    let mut doc = Document::open(&d.file("f.txt", b"")).unwrap();
    doc.set_history_limit(1000);
    let block = "ç".repeat(50); // 100 bytes
    for i in 0..20u64 {
        doc.edit(i * 100..i * 100, &block).unwrap();
        assert!(doc.history_bytes() <= 1000, "histórico dentro do limite: {}", doc.history_bytes());
    }
    assert_eq!(doc.history_bytes(), 1000);
    assert_eq!(doc.history_dropped(), 10);
    let mut undone = 0;
    while doc.undo().is_some() {
        undone += 1;
    }
    assert_eq!(undone, 10, "só as 10 unidades mais recentes podem ser desfeitas");
    assert_eq!(doc.bytes(), block.repeat(10).as_bytes(), "texto exato do ponto mais antigo guardado");
    assert!(doc.is_modified(), "o estado aberto não é mais alcançável: continua modificado");
    // Refazer tudo volta ao fim, com a contabilidade intacta.
    while doc.redo().is_some() {}
    assert_eq!(doc.bytes(), block.repeat(20).as_bytes());
    assert_eq!(doc.history_bytes(), 1000);
}

#[test]
fn operacao_unica_acima_do_limite_pode_ser_desfeita() {
    let d = TempDir::new("e4-big");
    let mut doc = Document::open(&d.file("f.txt", b"abc\r\n")).unwrap();
    doc.set_history_limit(1000);
    doc.edit(0..0, "antes ").unwrap();
    let big = "👨\u{200D}👩\u{200D}👧 漢字\r\n".repeat(400); // > 1000 bytes
    doc.set_selection(6, 6).unwrap();
    doc.replace_selection(&big).unwrap();
    assert!(doc.history_bytes() > 1000, "a unidade mais recente é mantida mesmo acima do limite");
    assert_eq!(doc.history_dropped(), 1, "a anterior foi descartada");
    doc.undo().unwrap();
    assert_eq!(doc.bytes(), b"antes abc\r\n");
    assert_eq!(doc.selection(), Selection::caret(6));
    assert!(doc.undo().is_none());
    doc.redo().unwrap();
    assert_eq!(doc.bytes().len(), 11 + big.len());
    // Uma edição nova descarta o refazer e a sua contabilidade.
    doc.undo().unwrap();
    doc.edit(0..0, "z").unwrap();
    assert_eq!(doc.history_bytes(), 1);
}

#[test]
#[ignore = "medições; rodar em release com --ignored --nocapture"]
fn medicoes_memoria_do_historico() {
    let d = TempDir::new("e4-mem");
    let rss = || -> u64 {
        let out = std::process::Command::new("/bin/ps").args(["-o", "rss=", "-p", &std::process::id().to_string()]).output().unwrap();
        String::from_utf8_lossy(&out.stdout).trim().parse::<u64>().unwrap() / 1024
    };
    let line = "    let ação = \"漢字 🎉\"; // comentário com texto\r\n";
    let mut s = String::new();
    while s.len() + line.len() <= 100 << 20 {
        s.push_str(line);
    }
    let mut doc = Document::open(&d.file("g.txt", s.as_bytes())).unwrap();
    drop(s);
    println!("100 MiB aberto: RSS {} MiB", rss());
    let paste = "colado 漢字 🎉 ação\r\n".repeat((50 << 20) / 26);
    let mid = doc.bytes().len() as u64 / 2 / line.len() as u64 * line.len() as u64;
    let t = Instant::now();
    doc.set_selection(mid, mid).unwrap();
    doc.replace_selection(&paste).unwrap();
    println!("colar {} MiB: {:?}; histórico {} MiB; RSS {} MiB", paste.len() >> 20, t.elapsed(), doc.history_bytes() >> 20, rss());
    let t = Instant::now();
    doc.undo().unwrap();
    println!("desfazer: {:?}; RSS {} MiB", t.elapsed(), rss());
    let t = Instant::now();
    doc.redo().unwrap();
    println!("refazer: {:?}; RSS {} MiB", t.elapsed(), rss());
    let ten = "x".repeat(10 << 20);
    for i in 0..20 {
        doc.edit(i * 10..i * 10, &ten).unwrap();
    }
    println!(
        "20 colagens de 10 MiB: histórico {} MiB (limite {} MiB), {} unidades descartadas; RSS {} MiB",
        doc.history_bytes() >> 20,
        orka_core::HISTORY_LIMIT_BYTES >> 20,
        doc.history_dropped(),
        rss()
    );
    assert!(doc.history_bytes() <= orka_core::HISTORY_LIMIT_BYTES);
}

#[test]
fn descarte_preserva_o_estado_salvo_como_base() {
    let d = TempDir::new("e4-base");
    let mut doc = Document::open(&d.file("f.txt", b"")).unwrap();
    doc.set_history_limit(300);
    doc.edit(0..0, &"a".repeat(100)).unwrap();
    doc.save().unwrap(); // estado salvo = depois da 1ª unidade
    doc.edit(100..100, &"b".repeat(100)).unwrap();
    doc.edit(200..200, &"c".repeat(100)).unwrap();
    doc.edit(300..300, &"d".repeat(100)).unwrap(); // descarta a 1ª (a salva)
    assert_eq!(doc.history_dropped(), 1);
    while doc.undo().is_some() {}
    assert_eq!(doc.bytes(), "a".repeat(100).as_bytes());
    assert!(!doc.is_modified(), "a base do histórico é o estado salvo: não modificado");
}
