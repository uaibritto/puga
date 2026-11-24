//! Contagem de terminadores mantida a cada edição (bloco 5): sempre igual à contagem
//! completa do texto, em qualquer sequência de edições, desfazer, refazer, substituir
//! tudo, Enter, indentação e operações de linha.

use orka_core::text::line_stats;
use orka_core::{Document, Indentation, SearchQuery};

fn full(d: &Document) -> orka_core::LineStats {
    let bytes = d.bytes();
    let body = if bytes.starts_with(b"\xEF\xBB\xBF") { &bytes[3..] } else { &bytes[..] };
    line_stats([std::str::from_utf8(body).unwrap()].into_iter())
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

/// Offset aleatório num limite de caractere.
fn boundary(d: &Document, rng: &mut Lcg) -> u64 {
    let text = String::from_utf8(d.bytes()).unwrap();
    let cuts: Vec<usize> = text.char_indices().map(|(i, _)| i).chain([text.len()]).collect();
    cuts[rng.below(cuts.len() as u64) as usize] as u64
}

#[test]
fn contagem_mantida_igual_a_contagem_completa() {
    let pieces = ["\r", "\n", "\r\n", "a", "ç", "日本", "🙂", "\r\r\n", "\n\r", " {", "}", "\t"];
    let mut rng = Lcg(7);
    for round in 0..40 {
        let mut d = Document::new_untitled();
        let start: String = (0..rng.below(30)).map(|_| pieces[rng.below(pieces.len() as u64) as usize]).collect();
        d.replace_selection(&start).unwrap();
        assert_eq!(d.ending_stats(), full(&d));
        for step in 0..150 {
            match rng.below(10) {
                0..=3 => {
                    let a = boundary(&d, &mut rng);
                    let b = boundary(&d, &mut rng);
                    let (a, b) = (a.min(b), a.max(b));
                    let text: String = (0..rng.below(3)).map(|_| pieces[rng.below(pieces.len() as u64) as usize]).collect();
                    d.edit(a..b, &text).unwrap();
                }
                4 => {
                    d.undo();
                }
                5 => {
                    d.redo();
                }
                6 => {
                    let r = d.search_snapshot().find_all(&SearchQuery { needle: "\r".into(), case_sensitive: true, whole_word: false }, usize::MAX).unwrap();
                    let _ = d.replace_ranges(&r.ranges, "\r\n", r.revision);
                }
                7 => {
                    let c = boundary(&d, &mut rng);
                    d.set_selection(c, c).unwrap();
                    let nl = if rng.below(2) == 0 { "\n" } else { "\r\n" };
                    let _ = d.insert_newline(nl);
                }
                8 => {
                    let (a, b) = (boundary(&d, &mut rng), boundary(&d, &mut rng));
                    d.set_selection(a, b).unwrap();
                    let (f, l) = d.selected_lines();
                    let _ = d.indent_lines(f, l, rng.below(2) == 0, Indentation::DEFAULT);
                }
                _ => {
                    let c = boundary(&d, &mut rng);
                    d.set_selection(c, c).unwrap();
                    match rng.below(4) {
                        0 => drop(d.move_lines(true)),
                        1 => drop(d.move_lines(false)),
                        2 => drop(d.duplicate_lines()),
                        _ => drop(d.delete_lines()),
                    }
                }
            }
            assert_eq!(d.ending_stats(), full(&d), "rodada {round}, passo {step}: {:?}", String::from_utf8(d.bytes()).unwrap());
            assert_eq!(d.info().line_endings, full(&d).endings());
            assert_eq!(d.info().lines, full(&d).lines);
        }
    }
}

#[test]
fn documento_aberto_e_recuperado() {
    let dir = std::env::temp_dir().join(format!("puga-endings-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let p = dir.join("a.txt");
    std::fs::write(&p, "\u{FEFF}um\r\ndois\r\ntrês").unwrap();
    let mut d = Document::open(&p).unwrap();
    assert_eq!(d.ending_stats(), full(&d), "aberto com BOM e CRLF");
    assert_eq!(d.info().line_endings, orka_core::LineEndings::Crlf);
    d.set_selection(3, 3).unwrap();
    d.replace_selection("\n").unwrap(); // agora é misto
    assert_eq!(d.info().line_endings, orka_core::LineEndings::Mixed);
    d.undo();
    assert_eq!(d.info().line_endings, orka_core::LineEndings::Crlf);
    let copy = d.recovery_snapshot().write(&dir.join("R"), "e", "").unwrap();
    let r = orka_core::read_recovery(&copy).unwrap();
    assert_eq!(r.document.ending_stats(), full(&r.document), "recuperado: recontado");
    std::fs::remove_dir_all(&dir).unwrap();
}
