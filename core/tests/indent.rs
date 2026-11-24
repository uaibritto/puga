//! Indentação (bloco 4, D4): detecção por amostragem, indentar e desindentar um bloco
//! numa unidade de desfazer, indentação repetida pelo Enter.

use orka_core::{Document, Indentation};

fn doc(text: &str) -> Document {
    let mut d = Document::new_untitled();
    d.replace_selection(text).unwrap();
    d
}

fn text(d: &Document) -> String {
    String::from_utf8(d.bytes()).unwrap()
}

#[test]
fn deteccao_em_arquivos_de_teste() {
    let tabs = "fn a() {\n\tif x {\n\t\ty();\n\t}\n}\n";
    let two = "def a():\n  if x:\n    y()\n  return 1\n\nclass B:\n  pass\n";
    let four = "fn a() {\n    if x {\n        y();\n    }\n}\n/*\n * comentário\n */\n";
    let eight = "int a() {\n        if (x) {\n                y();\n        }\n}\n";
    let mixed_spaces = "fn a() {\n    um();\n    dois();\n\ttrês();\n    if x {\n        quatro();\n    }\n}\n";
    let mixed_tabs = "fn a() {\n\tum();\n\tdois();\n    três();\n\tif x {\n\t\tquatro();\n\t}\n}\n";
    let flat = "sem indentação\nnenhuma linha\n\n";
    let crlf = "a {\r\n  b {\r\n    c\r\n  }\r\n}\r\n";
    assert_eq!(doc(tabs).detect_indentation(), Indentation { use_tabs: true, width: 4 }, "tabs");
    assert_eq!(doc(two).detect_indentation(), Indentation { use_tabs: false, width: 2 }, "2 espaços");
    assert_eq!(doc(four).detect_indentation(), Indentation { use_tabs: false, width: 4 }, "4 espaços (com \" * \" de comentário)");
    assert_eq!(doc(eight).detect_indentation(), Indentation { use_tabs: false, width: 8 }, "8 espaços");
    assert_eq!(doc(mixed_spaces).detect_indentation(), Indentation { use_tabs: false, width: 4 }, "misto, maioria espaços");
    assert_eq!(doc(mixed_tabs).detect_indentation(), Indentation { use_tabs: true, width: 4 }, "misto, maioria tabs");
    assert_eq!(doc(flat).detect_indentation(), Indentation::DEFAULT, "sem indentação: um tab, como o Tab simples");
    assert_eq!(doc(crlf).detect_indentation(), Indentation { use_tabs: false, width: 2 }, "CRLF");
    assert_eq!(doc("").detect_indentation(), Indentation::DEFAULT);
}

#[test]
fn deteccao_so_olha_o_comeco() {
    // 4 espaços nas primeiras linhas; o resto (muito maior) com tabs: a amostra decide.
    let mut t = String::from("fn a() {\n    um();\n    if x {\n        dois();\n    }\n}\n");
    t.push_str(&"\tlinha com tab\n".repeat(200_000));
    let d = doc(&t);
    let t0 = std::time::Instant::now();
    let style = d.detect_indentation();
    let ms = t0.elapsed().as_secs_f64() * 1000.0;
    assert_eq!(style, Indentation { use_tabs: true, width: 4 }, "a amostra de 2000 linhas tem mais tabs");
    assert!(ms < 50.0, "amostragem: {ms:.1} ms");
}

#[test]
fn indentar_e_desindentar_um_bloco() {
    let original = "a\r\n\r\n  b\n\tc\n      d\ne";
    let mut d = doc(original);
    // Seleção do meio da linha 0 ao meio da linha 4 (de trás para frente).
    d.set_selection(19, 1).unwrap();
    assert_eq!(d.selected_lines(), (0, 4));
    let style = Indentation { use_tabs: false, width: 4 };
    assert_eq!(d.indent_lines(0, 4, false, style).len(), 4, "a linha vazia (só \\r) não é indentada");
    assert_eq!(text(&d), "    a\r\n\r\n      b\n    \tc\n          d\ne");
    let s = d.selection();
    assert_eq!((s.anchor, s.head), (text(&d).find("\ne").unwrap() as u64, 0), "seleção cobre as linhas inteiras, na mesma direção");
    d.undo().unwrap();
    assert_eq!(text(&d), original, "um ⌘Z desfaz o bloco inteiro");
    assert_eq!((d.selection().anchor, d.selection().head), (19, 1), "e devolve a seleção de antes");
    d.redo().unwrap();
    assert_eq!(text(&d), "    a\r\n\r\n      b\n    \tc\n          d\ne");
    assert_eq!(d.selection().head, 0, "refazer volta à seleção das linhas inteiras");

    // Desindentar: um tab, ou até `width` espaços.
    let mut d = doc("\t\tx\n   y\n      z\nw\n");
    d.set_selection(0, 14).unwrap();
    assert_eq!(d.indent_lines(0, 3, true, Indentation { use_tabs: true, width: 4 }).len(), 3);
    assert_eq!(text(&d), "\tx\ny\n  z\nw\n");
    let before_undo = d.can_undo();
    // Nada a tirar: nenhuma unidade nova de desfazer.
    let mut flat = doc("a\nb\n");
    flat.set_selection(0, 3).unwrap();
    let undo_count = flat.history_bytes();
    assert!(flat.indent_lines(0, 1, true, Indentation::DEFAULT).is_empty());
    assert_eq!(flat.history_bytes(), undo_count);
    assert!(before_undo);
}

#[test]
fn linhas_abrangidas_pela_selecao() {
    let mut d = doc("um\ndois\ntrês\n");
    d.set_selection(0, 3).unwrap(); // termina no começo da linha 1
    assert_eq!(d.selected_lines(), (0, 0), "fim na coluna 0 não inclui a linha");
    d.set_selection(1, 4).unwrap();
    assert_eq!(d.selected_lines(), (0, 1));
    d.set_selection(5, 5).unwrap();
    assert_eq!(d.selected_lines(), (1, 1), "cursor: a linha dele");
}

#[test]
fn enter_repete_a_indentacao() {
    let mut d = doc("\t  if x {\n");
    d.set_selection(9, 9).unwrap();
    assert_eq!(d.leading_indentation(), "\t  ");
    d.set_selection(2, 2).unwrap();
    assert_eq!(d.leading_indentation(), "\t ", "só até o cursor");
    let d2 = doc("sem\n");
    assert_eq!(d2.leading_indentation(), "");
}
