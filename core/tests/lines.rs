//! Operações de linha (bloco 5): mover, duplicar e apagar, com uma unidade de desfazer.

use orka_core::Document;

/// Documento com o texto de `t`, onde `[` e `]` marcam âncora e cabeça (ou `|` o cursor).
fn doc(t: &str) -> Document {
    let clean: String = t.chars().filter(|c| !matches!(c, '[' | ']' | '|')).collect();
    let mut d = Document::new_untitled();
    d.replace_selection(&clean).unwrap();
    let pos = |m: char| {
        let mut skip = 0;
        for (i, c) in t.char_indices() {
            if c == m {
                return Some((i - skip) as u64);
            }
            if matches!(c, '[' | ']' | '|') {
                skip += 1;
            }
        }
        None
    };
    if let Some(c) = pos('|') {
        d.set_selection(c, c).unwrap();
    } else {
        d.set_selection(pos('[').unwrap(), pos(']').unwrap()).unwrap();
    }
    d
}

/// Texto com a seleção marcada (`|` para cursor; `[`/`]` para âncora/cabeça).
fn show(d: &Document) -> String {
    let mut t = String::from_utf8(d.bytes()).unwrap();
    let s = d.selection();
    if s.anchor == s.head {
        t.insert(s.head as usize, '|');
    } else if s.anchor < s.head {
        t.insert(s.head as usize, ']');
        t.insert(s.anchor as usize, '[');
    } else {
        t.insert(s.anchor as usize, '[');
        t.insert(s.head as usize, ']');
    }
    t
}

#[test]
fn mover_para_cima_e_para_baixo() {
    let mut d = doc("um\ndo|is\ntrês\n");
    d.move_lines(true).unwrap();
    assert_eq!(show(&d), "do|is\num\ntrês\n", "a linha sobe; o cursor vai junto, na mesma coluna");
    assert!(d.move_lines(true).is_none(), "na primeira linha: nada");
    d.move_lines(false).unwrap();
    d.move_lines(false).unwrap();
    assert_eq!(show(&d), "um\ntrês\ndo|is\n");
    assert!(d.move_lines(false).is_none(), "não desce para a linha vazia final (a quebra final fica)");
    // Bloco de várias linhas, seleção de trás para frente.
    let mut b = doc("a\nb]b\ncc[c\nd\n");
    b.move_lines(false).unwrap();
    assert_eq!(show(&b), "a\nd\nb]b\ncc[c\n");
    b.move_lines(true).unwrap();
    b.move_lines(true).unwrap();
    assert_eq!(show(&b), "b]b\ncc[c\na\nd\n");
    // Um ⌘Z desfaz cada movimento inteiro.
    b.undo().unwrap();
    assert_eq!(show(&b), "a\nb]b\ncc[c\nd\n");
}

#[test]
fn crlf_e_ultima_linha_sem_quebra() {
    let mut d = doc("um\r\ndois\r\ntr|ês");
    d.move_lines(true).unwrap();
    assert_eq!(show(&d), "um\r\ntr|ês\r\ndois", "CRLF continua nos lugares; a última continua sem quebra");
    d.move_lines(true).unwrap();
    assert_eq!(show(&d), "tr|ês\r\num\r\ndois");
    d.undo().unwrap();
    d.undo().unwrap();
    assert_eq!(show(&d), "um\r\ndois\r\ntr|ês");
    // A seleção que termina na coluna 0 da linha de baixo não leva essa linha.
    let mut e = doc("[a\nb\n]c\n");
    e.move_lines(false).unwrap();
    assert_eq!(String::from_utf8(e.bytes()).unwrap(), "c\na\nb\n");
}

#[test]
fn duplicar() {
    let mut d = doc("um\ndo|is\ntrês\n");
    d.duplicate_lines().unwrap();
    assert_eq!(show(&d), "um\ndois\ndo|is\ntrês\n", "a cópia entra embaixo e o cursor vai para ela");
    d.undo().unwrap();
    assert_eq!(show(&d), "um\ndo|is\ntrês\n");
    // Bloco na última linha, sem quebra final: usa a quebra dada.
    let mut e = doc("a\r\n[b\r\nc]");
    e.duplicate_lines().unwrap();
    assert_eq!(show(&e), "a\r\nb\r\nc\r\n[b\r\nc]");
    // Última linha, sem bloco de várias linhas: a quebra da linha de cima.
    let mut g = doc("a\r\nb|");
    g.duplicate_lines().unwrap();
    assert_eq!(show(&g), "a\r\nb\r\nb|");
    let mut h = doc("só|");
    h.duplicate_lines().unwrap();
    assert_eq!(show(&h), "só\nsó|", "arquivo de uma linha só: \\n");
    // Seleção até a coluna 0 da linha de baixo: a cópia fica selecionada do mesmo jeito.
    let mut f = doc("[a\n]b\n");
    f.duplicate_lines().unwrap();
    assert_eq!(show(&f), "a\n[a\n]b\n");
}

#[test]
fn apagar() {
    let mut d = doc("um\ndo|is\ntrês\n");
    d.delete_lines().unwrap();
    assert_eq!(show(&d), "um\ntr|ês\n", "o cursor fica na linha seguinte, na mesma coluna");
    d.undo().unwrap();
    assert_eq!(show(&d), "um\ndo|is\ntrês\n", "um ⌘Z devolve a linha");
    let mut last = doc("um\ndois\ntr|ês");
    last.delete_lines().unwrap();
    assert_eq!(show(&last), "um\ndo|is", "última linha sem quebra: some a quebra de antes");
    let mut block = doc("a\n[b\nc]\nd\n");
    block.delete_lines().unwrap();
    assert_eq!(show(&block), "a\nd|\n", "mesma coluna da cabeça da seleção (1)");
    let mut all = doc("[só\n]");
    all.delete_lines().unwrap();
    assert_eq!(show(&all), "|");
    assert!(all.delete_lines().is_none(), "documento vazio: nada");
}

#[test]
fn bloco_com_a_linha_vazia_final() {
    // Selecionar até o fim (inclusive a linha vazia final) e apagar: a quebra final fica.
    let mut d = doc("[a\nb\n]");
    d.delete_lines().unwrap();
    assert_eq!(show(&d), "|");
    let mut m = doc("x\n[a\nb\n]");
    m.move_lines(true).unwrap();
    assert_eq!(String::from_utf8(m.bytes()).unwrap(), "a\nb\nx\n", "a linha vazia final não sobe");
}

/// Medição (cargo test --release -- --ignored medir_linhas).
#[test]
#[ignore]
fn medir_linhas() {
    let line = "let valor = ação + 1; // 日本 🙂\n";
    let big = line.repeat((100 << 20) / line.len());
    let mut d = Document::new_untitled();
    d.replace_selection(&big).unwrap();
    let mid = (big.len() / 2 / line.len() * line.len()) as u64 + 3;
    d.set_selection(mid, mid).unwrap();
    for (name, f) in [("mover ↑", 0), ("mover ↓", 1), ("duplicar", 2), ("apagar", 3)] {
        let t = std::time::Instant::now();
        match f {
            0 => drop(d.move_lines(true)),
            1 => drop(d.move_lines(false)),
            2 => drop(d.duplicate_lines()),
            _ => drop(d.delete_lines()),
        }
        println!("{name}: {:.2} ms", t.elapsed().as_secs_f64() * 1000.0);
    }
}
