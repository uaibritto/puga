//! Correspondência da abertura rápida (ADR 0007, Q8; etapa E4).
//!
//! - Aproximada por **subsequência**, sem diferenciar maiúsculas na busca: a dobra Unicode
//!   de minúsculas da biblioteca padrão do Rust (sem dependência). Os nomes continuam em
//!   bytes (RB4); o texto comparado é derivado deles (UTF-8 com substituição).
//! - A consulta chega em NFC e em NFD (o Swift normaliza): vale a melhor das duas.
//! - **Pontuação:** começo do nome, começo de palavra (depois de `/`, `_`, `-`, `.`,
//!   espaço, ou numa mudança de minúscula para maiúscula), trechos contíguos, nome antes de
//!   caminho (casar só no nome vale mais que casar no caminho), e menos espaço entre as
//!   letras.
//! - **Desempate:** caminho mais curto; depois, a ordem dos bytes do caminho relativo (a
//!   ordem do Finder não se aplica aqui, ADR 0006, T2).
//! - Nada da consulta é guardado, registrado ou persistido.

/// Resultados por consulta, no máximo (provisório, ADR 0007, seção 10).
pub const MAX_RESULTS: usize = 100;

/// Um candidato: o texto exibido (derivado dos bytes) e onde começa o nome nele.
pub struct Candidate<'a> {
    pub text: &'a str,
    pub name_start: usize,
}

/// Consulta preparada: as formas (NFC e NFD) em minúsculas, sem repetição.
pub struct Query {
    variants: Vec<Vec<char>>,
    /// A consulta é ASCII (uma forma só): caminho rápido em bytes, com o mesmo resultado.
    ascii: Option<Vec<u8>>,
    /// Letras e algarismos ASCII que a consulta exige (filtro prévio).
    mask: u64,
    scratch: std::cell::RefCell<Scratch>,
}

/// Máscara das letras e algarismos ASCII presentes (minúsculas): bit 0–25 letras, 26–35
/// algarismos. Outros bytes não entram (o filtro só descarta, nunca aceita sozinho).
pub fn ascii_mask(bytes: &[u8]) -> u64 {
    let mut m = 0u64;
    for &b in bytes {
        let l = b.to_ascii_lowercase();
        if l.is_ascii_lowercase() {
            m |= 1 << (l - b'a');
        } else if l.is_ascii_digit() {
            m |= 1 << (26 + (l - b'0'));
        }
    }
    m
}

#[derive(Default)]
struct Scratch {
    chars: Vec<(char, bool)>,
    prev: Vec<i64>,
    cur: Vec<i64>,
}

impl Query {
    /// `forms`: a consulta em cada normalização (bytes UTF-8). Formas vazias ou iguais são
    /// ignoradas.
    pub fn new(forms: &[&[u8]]) -> Query {
        let mut variants: Vec<Vec<char>> = Vec::new();
        for f in forms {
            let s = String::from_utf8_lossy(f);
            let v: Vec<char> = s.chars().flat_map(char::to_lowercase).collect();
            if !v.is_empty() && !variants.contains(&v) {
                variants.push(v);
            }
        }
        let ascii = match variants.as_slice() {
            [only] if only.iter().all(char::is_ascii) => Some(only.iter().map(|&c| c as u8).collect::<Vec<u8>>()),
            _ => None,
        };
        let mask = ascii.as_deref().map_or(0, ascii_mask);
        Query { variants, ascii, mask, scratch: Default::default() }
    }

    /// Pontuação de um candidato da tabela do índice: `mask` é a máscara do texto
    /// ([`ascii_mask`]) e `ascii` diz se o texto é ASCII (caminho rápido).
    pub fn score_table(&self, c: &Candidate, mask: u64, ascii: bool) -> Option<i64> {
        if self.mask & !mask != 0 {
            return None;
        }
        match (&self.ascii, ascii) {
            (Some(q), true) => {
                let mut scratch = self.scratch.borrow_mut();
                let text = c.text.as_bytes();
                if let Some(s) = match_ascii(q, &text[c.name_start..], true, &mut scratch) {
                    return Some(NAME_BONUS + s);
                }
                match_ascii(q, text, false, &mut scratch)
            }
            _ => self.score(c),
        }
    }

    pub fn is_empty(&self) -> bool {
        self.variants.is_empty()
    }

    /// Pontuação do candidato, ou `None` se não casa. Maior é melhor.
    pub fn score(&self, c: &Candidate) -> Option<i64> {
        let mut scratch = self.scratch.borrow_mut();
        self.variants.iter().filter_map(|q| score_one(q, c, &mut scratch)).max()
    }
}

const NAME_BONUS: i64 = 100_000;
const START_OF_NAME: i64 = 30;
const WORD_START: i64 = 16;
const CONTIGUOUS: i64 = 12;
const NEG: i64 = i64::MIN / 4;

fn score_one(q: &[char], c: &Candidate, scratch: &mut Scratch) -> Option<i64> {
    let name = &c.text[c.name_start..];
    if let Some(s) = match_seg(q, name, true, scratch) {
        return Some(NAME_BONUS + s);
    }
    match_seg(q, c.text, false, scratch)
}

/// O mesmo que [`match_seg`], em bytes ASCII, sem alocação.
fn match_ascii(q: &[u8], text: &[u8], is_name: bool, s: &mut Scratch) -> Option<i64> {
    // Teste rápido de subsequência.
    let mut qi = 0;
    for &b in text {
        if qi < q.len() && b.to_ascii_lowercase() == q[qi] {
            qi += 1;
        }
    }
    if qi < q.len() {
        return None;
    }
    let n = text.len();
    s.prev.clear();
    s.prev.resize(n, NEG);
    s.cur.clear();
    s.cur.resize(n, NEG);
    for (i, &qc) in q.iter().enumerate() {
        let mut running = NEG;
        for j in 0..n {
            if i > 0 && j >= 2 && s.prev[j - 2] > NEG {
                running = running.max(s.prev[j - 2] + (j - 2) as i64);
            }
            let b = text[j];
            if b.to_ascii_lowercase() != qc {
                s.cur[j] = NEG;
                continue;
            }
            let ws = j == 0 || is_separator(text[j - 1] as char) || (text[j - 1].is_ascii_lowercase() && b.is_ascii_uppercase());
            let bonus = (if ws { WORD_START } else { 0 }) + (if j == 0 && is_name { START_OF_NAME } else { 0 });
            s.cur[j] = if i == 0 {
                bonus
            } else {
                let contiguous = if j >= 1 && s.prev[j - 1] > NEG { s.prev[j - 1] + CONTIGUOUS } else { NEG };
                let gap = if running > NEG { running - (j as i64 - 1) } else { NEG };
                let best = contiguous.max(gap);
                if best > NEG { best + bonus } else { NEG }
            };
        }
        std::mem::swap(&mut s.prev, &mut s.cur);
    }
    s.prev.iter().copied().filter(|v| *v > NEG).max()
}

fn is_separator(ch: char) -> bool {
    matches!(ch, '/' | '_' | '-' | '.' | ' ')
}

/// Teste rápido: `q` (em minúsculas) é subsequência de `text` (sem montar nada).
fn is_subsequence(q: &[char], text: &str) -> bool {
    let mut qi = 0;
    for ch in text.chars() {
        for l in ch.to_lowercase() {
            if qi < q.len() && l == q[qi] {
                qi += 1;
            }
        }
        if qi == q.len() {
            return true;
        }
    }
    qi == q.len()
}

/// Melhor correspondência de `q` (em minúsculas) como subsequência de `text`, por
/// programação dinâmica: cada letra casada ganha pelo começo de palavra e pelo começo do
/// nome; letras contíguas ganham mais; cada caractere pulado entre duas letras casadas
/// custa 1. `is_name`: o texto é o nome.
fn match_seg(q: &[char], text: &str, is_name: bool, s: &mut Scratch) -> Option<i64> {
    if !is_subsequence(q, text) {
        return None;
    }
    s.chars.clear();
    let mut prev_ch: Option<char> = None;
    for ch in text.chars() {
        let word_start = match prev_ch {
            None => true,
            Some(p) => is_separator(p) || (p.is_lowercase() && ch.is_uppercase()),
        };
        for (k, l) in ch.to_lowercase().enumerate() {
            s.chars.push((l, word_start && k == 0));
        }
        prev_ch = Some(ch);
    }
    let n = s.chars.len();
    s.prev.clear();
    s.prev.resize(n, NEG);
    s.cur.clear();
    s.cur.resize(n, NEG);
    let bonus = |j: usize, ws: bool| (if ws { WORD_START } else { 0 }) + (if j == 0 && is_name { START_OF_NAME } else { 0 });
    for (i, &qc) in q.iter().enumerate() {
        // Maior prev[k] + k para k ≤ j − 2 (letra anterior com pulo).
        let mut running = NEG;
        for j in 0..n {
            if i > 0 && j >= 2 && s.prev[j - 2] > NEG {
                running = running.max(s.prev[j - 2] + (j - 2) as i64);
            }
            let (ch, ws) = s.chars[j];
            if ch != qc {
                s.cur[j] = NEG;
                continue;
            }
            let b = bonus(j, ws);
            s.cur[j] = if i == 0 {
                b
            } else {
                let contiguous = if j >= 1 && s.prev[j - 1] > NEG { s.prev[j - 1] + CONTIGUOUS } else { NEG };
                let gap = if running > NEG { running - (j as i64 - 1) } else { NEG };
                let best = contiguous.max(gap);
                if best > NEG { best + b } else { NEG }
            };
        }
        std::mem::swap(&mut s.prev, &mut s.cur);
    }
    s.prev.iter().copied().filter(|v| *v > NEG).max()
}

/// Ordena e corta candidatos pontuados: os `limit` melhores, na ordem de exibição. Devolve
/// (total de correspondências, os escolhidos como (pontuação, índice)).
pub fn top(mut scored: Vec<(i64, usize)>, paths: &[&[u8]], limit: usize) -> (usize, Vec<(i64, usize)>) {
    let total = scored.len();
    let cmp = |a: &(i64, usize), b: &(i64, usize)| b.0.cmp(&a.0).then_with(|| paths[a.1].len().cmp(&paths[b.1].len())).then_with(|| paths[a.1].cmp(paths[b.1]));
    if scored.len() > limit {
        scored.select_nth_unstable_by(limit, cmp);
        scored.truncate(limit);
    }
    scored.sort_by(cmp);
    (total, scored)
}

/// Ordena uma lista pequena de caminhos (documentos abertos): os que casam, do melhor para o
/// pior. `paths`: texto em bytes; `name_starts`: onde começa o nome em cada um.
pub fn rank_paths(query: &Query, paths: &[&[u8]], name_starts: &[usize]) -> Vec<(i64, usize)> {
    let texts: Vec<String> = paths.iter().map(|p| String::from_utf8_lossy(p).into_owned()).collect();
    let scored: Vec<(i64, usize)> = texts
        .iter()
        .enumerate()
        .filter_map(|(i, t)| {
            let ns = char_boundary(t, name_starts.get(i).copied().unwrap_or(0));
            query.score(&Candidate { text: t, name_start: ns }).map(|s| (s, i))
        })
        .collect();
    top(scored, paths, usize::MAX).1
}

/// Posição em bytes ajustada para uma fronteira de caractere (o texto derivado pode ter
/// substituições).
pub fn char_boundary(s: &str, mut i: usize) -> usize {
    i = i.min(s.len());
    while i > 0 && !s.is_char_boundary(i) {
        i -= 1;
    }
    i
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(q: &str, text: &str) -> Option<i64> {
        let name_start = text.rfind('/').map_or(0, |i| i + 1);
        Query::new(&[q.as_bytes()]).score(&Candidate { text, name_start })
    }

    #[test]
    fn subsequencia_maiusculas_e_preferencias() {
        assert!(s("mr", "src/main.rs").is_some());
        assert!(s("xyz", "src/main.rs").is_none());
        assert!(s("MAIN", "src/main.rs").is_some(), "sem diferenciar maiúsculas");
        // Nome antes de caminho.
        assert!(s("main", "main/x.rs").unwrap() < s("main", "src/main.rs").unwrap());
        // Começo do nome e contíguo valem mais.
        assert!(s("ma", "src/main.rs").unwrap() > s("ma", "src/xmxa.rs").unwrap());
        // Começo de palavra (mudança de caixa) vale mais que o meio.
        assert!(s("pt", "ProjectTree.swift").unwrap() > s("pt", "propertylist.swift").unwrap());
        // O caminho rápido em bytes dá o mesmo que o caminho geral.
        for (q, t) in [("pt", "src/ProjectTree.swift"), ("main", "a/b/main.rs"), ("mrs", "src/main.rs"), ("x", "src/main.rs"), ("ssw", "Sources/Swift/x.swift")] {
            let query = Query::new(&[q.as_bytes()]);
            let name_start = t.rfind('/').map_or(0, |i| i + 1);
            let c = Candidate { text: t, name_start };
            assert_eq!(query.score_table(&c, ascii_mask(t.as_bytes()), true), query.score(&c), "{q} em {t}");
        }
        // Unicode: dobra de maiúsculas fora do ASCII.
        assert!(s("ÉB", "src/ébano.txt").is_some());
    }
}
