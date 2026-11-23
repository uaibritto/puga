//! Busca e substituição (bloco 4, D3): resultados idênticos a uma busca de referência
//! ingênua, inclusive com acentos, CJK, emoji, combinantes e CRLF; substituir tudo e
//! desfazer devolvem os bytes originais.

use orka_core::{Document, ReplaceError, SearchError, SearchQuery};

/// Minúscula simples (mesma regra documentada no núcleo).
fn fold(c: char) -> char {
    let mut l = c.to_lowercase();
    match (l.next(), l.next()) {
        (Some(a), None) => a,
        _ => c,
    }
}

fn is_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// Busca de referência: da esquerda para a direita, em cada limite de caractere, a
/// primeira ocorrência válida; depois de aceitar, continua do fim dela.
fn reference(hay: &str, q: &SearchQuery) -> Vec<(u64, u64)> {
    reference_from(hay, q, 0)
}

/// Como `reference`, começando no caractere `first` (o anterior conta como vizinho).
fn reference_from(hay: &str, q: &SearchQuery, first: usize) -> Vec<(u64, u64)> {
    let chars: Vec<(usize, char)> = hay.char_indices().collect();
    let needle: Vec<char> = q.needle.chars().collect();
    let n = needle.len();
    let eq = |a: char, b: char| if q.case_sensitive { a == b } else { fold(a) == fold(b) };
    let mut out = Vec::new();
    let mut i = first;
    while i + n <= chars.len() {
        let ok = (0..n).all(|j| eq(chars[i + j].1, needle[j]))
            && (!q.whole_word || ((i == 0 || !is_word(chars[i - 1].1)) && (i + n == chars.len() || !is_word(chars[i + n].1))));
        if ok {
            let s = chars[i].0;
            let e = if i + n < chars.len() { chars[i + n].0 } else { hay.len() };
            out.push((s as u64, e as u64));
            i += n;
        } else {
            i += 1;
        }
    }
    out
}

fn doc(text: &str) -> Document {
    let mut d = Document::new_untitled();
    d.replace_selection(text).unwrap();
    d
}

fn q(needle: &str, case_sensitive: bool, whole_word: bool) -> SearchQuery {
    SearchQuery { needle: needle.into(), case_sensitive, whole_word }
}

fn found(d: &Document, query: &SearchQuery) -> Vec<(u64, u64)> {
    d.search_snapshot().find_all(query, usize::MAX).unwrap().ranges.into_iter().map(|r| (r.start, r.end)).collect()
}

#[test]
fn casos_unicode_conhecidos() {
    let text = "Ação ação AÇÃO\r\n日本語の日本 🙂🙂 e\u{301} é\nKelvin \u{212A} k ß ẞ İi _a a_ aaaa";
    let d = doc(text);
    let cases = [
        q("ação", true, false),
        q("ação", false, false),
        q("日本", true, false),
        q("🙂", true, false),
        q("\r\n", true, false),
        q("\n", true, false),
        q("é", true, false),        // composto: não encontra "e" + acento combinante
        q("e\u{301}", true, false), // combinante: não encontra o composto
        q("k", false, false),       // Kelvin (U+212A) tem minúscula simples "k"
        q("ß", false, false),       // ẞ → ß
        q("i", false, false),       // İ tem minúscula de dois caracteres: não vira "i"
        q("a", true, true),         // palavra inteira: "_a" e "a_" não contam
        q("aa", true, false),       // sem sobreposição: 2 ocorrências em "aaaa"
        q("ÇÃO", false, true),
        q("o\r\n日", true, false),  // atravessa a quebra de linha
    ];
    for c in &cases {
        assert_eq!(found(&d, c), reference(text, c), "{c:?}");
    }
    assert_eq!(found(&d, &q("é", true, false)).len(), 1);
    assert_eq!(found(&d, &q("aa", true, false)).len(), 2);
    assert_eq!(found(&d, &q("k", false, false)).len(), 3, "K de Kelvin, \u{212A} e k");
}

/// Gerador determinístico (sem dependências).
struct Lcg(u64);
impl Lcg {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        self.0 >> 33
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
}

#[test]
fn diferencial_contra_a_referencia() {
    let alphabet = ['a', 'A', 'b', 'é', 'É', 'e', '\u{301}', '日', '本', '🙂', '\r', '\n', ' ', '_', 'K', 'k', '\u{212A}', 'ß', 'ẞ', 'İ', 'i', '1'];
    let mut rng = Lcg(42);
    for round in 0..3000 {
        // Textos curtos e, às vezes, longos (vários pedaços da rope).
        let len = if round % 50 == 0 { 6_000 } else { rng.below(200) as usize };
        let hay: String = (0..len).map(|_| alphabet[rng.below(alphabet.len() as u64) as usize]).collect();
        let nlen = 1 + rng.below(4) as usize;
        let needle: String = (0..nlen).map(|_| alphabet[rng.below(alphabet.len() as u64) as usize]).collect();
        let query = q(&needle, rng.below(2) == 0, rng.below(3) == 0);
        // Documento montado por várias edições (a rope fica com vários pedaços).
        let mut d = Document::new_untitled();
        let mut cursor = 0;
        while cursor < hay.len() {
            let mut end = (cursor + 997).min(hay.len());
            while !hay.is_char_boundary(end) {
                end += 1;
            }
            d.replace_selection(&hay[cursor..end]).unwrap();
            cursor = end;
        }
        assert_eq!(d.bytes(), hay.as_bytes());
        let all = reference(&hay, &query);
        assert_eq!(found(&d, &query), all, "rodada {round}: {query:?} em {hay:?}");
        // Próxima a partir de um ponto qualquer: a busca ingênua começando ali.
        let nchars = hay.chars().count();
        let from_char = if nchars == 0 { 0 } else { rng.below(nchars as u64 + 1) as usize };
        let from = hay.char_indices().nth(from_char).map_or(hay.len(), |(b, _)| b) as u64;
        let expected = reference_from(&hay, &query, from_char).first().copied().or_else(|| all.first().copied());
        let got = d.search_snapshot().find_next(&query, from, false, true).unwrap().map(|r| (r.start, r.end));
        assert_eq!(got, expected, "rodada {round}: próxima a partir de {from}");
    }
}

#[test]
fn proxima_anterior_e_volta() {
    let text = "um dois um três um";
    let d = doc(text);
    let s = d.search_snapshot();
    let um = q("um", true, false);
    assert_eq!(s.find_next(&um, 0, false, true).unwrap(), Some(0..2));
    assert_eq!(s.find_next(&um, 1, false, true).unwrap(), Some(8..10));
    // "três" tem 5 bytes: o último "um" é 17..19.
    assert_eq!(s.find_next(&um, 18, false, false).unwrap(), None);
    assert_eq!(s.find_next(&um, 18, false, true).unwrap(), Some(0..2), "dá a volta");
    assert_eq!(s.find_next(&um, 8, true, true).unwrap(), Some(0..2));
    assert_eq!(s.find_next(&um, 0, true, false).unwrap(), None);
    assert_eq!(s.find_next(&um, 0, true, true).unwrap(), Some(17..19), "para trás, dá a volta");
    assert_eq!(s.find_next(&q("zz", true, false), 0, false, true).unwrap(), None);
    assert_eq!(s.find_all(&q("", true, false), 10), Err(SearchError::EmptyQuery));
}

#[test]
fn limite_e_cancelamento() {
    let text = "x ".repeat(100_000);
    let d = doc(&text);
    let s = d.search_snapshot();
    let r = s.find_all(&q("x", true, false), 10).unwrap();
    assert_eq!(r.total, 100_000, "o total conta além do limite");
    assert_eq!(r.ranges.len(), 10);
    assert_eq!(r.revision, d.revision());
    s.cancel();
    assert_eq!(s.find_all(&q("x", true, false), 10), Err(SearchError::Cancelled));
}

#[test]
fn a_copia_nao_ve_edicoes_posteriores() {
    let mut d = doc("abc abc");
    let s = d.search_snapshot();
    d.replace_selection(" abc").unwrap();
    let r = s.find_all(&q("abc", true, false), 100).unwrap();
    assert_eq!(r.total, 2);
    assert!(r.revision < d.revision());
}

#[test]
fn substituir_tudo_e_um_desfazer() {
    let text = "Ação e ação;\r\nAÇÃO 🙂 ação\n";
    let mut d = doc(text);
    let original = d.bytes();
    let query = q("ação", false, false);
    let r = d.search_snapshot().find_all(&query, usize::MAX).unwrap();
    assert_eq!(r.total, 4);
    let ranges: Vec<_> = r.ranges.clone();
    let sum = d.replace_ranges(&ranges, "x→y", r.revision).unwrap();
    assert_eq!(sum.count, 4);
    assert_eq!(sum.first_line, 0);
    assert_eq!(String::from_utf8(d.bytes()).unwrap(), "x→y e x→y;\r\nx→y 🙂 x→y\n");
    assert_eq!(d.selection().head, "x→y".len() as u64, "cursor no fim da primeira troca");
    assert!(d.is_modified() && d.can_undo());
    let sum_edit = sum.edit.clone().unwrap();
    assert_eq!((sum_edit.start, sum_edit.removed_line_breaks, sum_edit.inserted_line_breaks), (0, 1, 1), "um único trecho, do início da primeira ao fim da última");
    let undone = d.undo().unwrap();
    assert_eq!(undone.len(), 1, "desfazer descreve a troca como um único trecho");
    assert_eq!(d.bytes(), original, "um ⌘Z devolve os bytes originais");
    assert!(d.can_undo(), "a digitação de antes continua no histórico");
    assert!(!d.can_undo() || d.bytes() == original);
    d.redo().unwrap();
    assert_eq!(String::from_utf8(d.bytes()).unwrap(), "x→y e x→y;\r\nx→y 🙂 x→y\n");

    // Revisão antiga: nada muda.
    let stale = d.search_snapshot().find_all(&q("x", true, false), 10).unwrap();
    d.replace_selection("!").unwrap();
    let before = d.bytes();
    assert!(matches!(d.replace_ranges(&stale.ranges, "z", stale.revision), Err(ReplaceError::StaleRevision { .. })));
    assert_eq!(d.bytes(), before);
    // Fora de ordem, ou no meio de um caractere: recusado, nada muda.
    let rev = d.revision();
    assert_eq!(d.replace_ranges(&[4..5, 0..1], "z", rev), Err(ReplaceError::Unordered));
    // "x→y!…": o byte 2 fica no meio de "→" (3 bytes).
    assert!(matches!(d.replace_ranges(std::slice::from_ref(&(1..2)), "z", rev), Err(ReplaceError::Edit(_))));
    assert_eq!(d.bytes(), before);
}

#[test]
fn substituir_tudo_grande() {
    let line = "uma linha com palavra e outra palavra\n";
    let text = line.repeat(50_000);
    let mut d = doc(&text);
    let original = d.bytes();
    let r = d.search_snapshot().find_all(&q("palavra", true, true), usize::MAX).unwrap();
    assert_eq!(r.total, 100_000);
    d.replace_ranges(&r.ranges, "termo", r.revision).unwrap();
    assert_eq!(d.bytes(), text.replace("palavra", "termo").as_bytes());
    // Digitar depois e desfazer as duas unidades: original.
    d.set_selection(0, 0).unwrap();
    d.replace_selection("início ").unwrap();
    d.undo().unwrap();
    d.undo().unwrap();
    assert_eq!(d.bytes(), original);
}

/// Medição (cargo test --release -- --ignored medir): busca em 100 MiB.
#[test]
#[ignore]
fn medir_busca_100_mib() {
    let line = "fn exemplo(ação: u32) -> 日本 { let valor = ação + 1; } // comentário 🙂\n";
    let text = line.repeat((100 << 20) / line.len());
    let d = doc(&text);
    for query in [q("valor", true, false), q("VALOR", false, false), q("valor", true, true), q("não existe", true, false)] {
        let s = d.search_snapshot();
        let t = std::time::Instant::now();
        let first = s.find_next(&query, 50 << 20, false, true).unwrap();
        let t_first = t.elapsed();
        let t = std::time::Instant::now();
        let all = s.find_all(&query, 1_000_000).unwrap();
        println!("{query:?}: primeira {:?} em {:.1} ms; total {} em {:.0} ms", first.map(|r| r.start), t_first.as_secs_f64() * 1000.0, all.total, t.elapsed().as_secs_f64() * 1000.0);
    }
}

#[test]
fn substituir_tudo_e_desfazer_volta_ao_estado_salvo() {
    let path = std::env::temp_dir().join(format!("orka-d3-salvo-{}.txt", std::process::id()));
    std::fs::write(&path, "a b a\r\nb a\n").unwrap();
    let mut d = Document::open(&path).unwrap();
    let r = d.search_snapshot().find_all(&q("a", true, true), usize::MAX).unwrap();
    d.replace_ranges(&r.ranges, "ç", r.revision).unwrap();
    assert!(d.is_modified());
    d.save().unwrap();
    assert!(!d.is_modified());
    assert_eq!(std::fs::read(&path).unwrap(), "ç b ç\r\nb ç\n".as_bytes());
    d.undo().unwrap();
    assert!(d.is_modified());
    d.redo().unwrap();
    assert!(!d.is_modified(), "refazer até o ponto salvo: sem alterações");
    d.undo().unwrap();
    assert_eq!(d.bytes(), b"a b a\r\nb a\n");
    std::fs::remove_file(&path).unwrap();
}
