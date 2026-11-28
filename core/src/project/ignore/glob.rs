//! Correspondência de padrões de exclusão (ADR 0007, Q2), com a semântica do `wildmatch`
//! do Git (modo `WM_PATHNAME`), mas **sem retrocesso**: o padrão vira uma sequência de
//! peças e a correspondência é uma simulação de autômato, em tempo proporcional a
//! (bytes do texto × peças do padrão). Padrões patológicos não explodem.
//!
//! Semântica reproduzida (conferida contra `git check-ignore --no-index`, Git 2.54):
//! - `?` e `[...]` nunca casam com `/`; `*` casa com qualquer sequência sem `/`.
//! - `**` só é especial quando começa o padrão ou vem depois de `/`, e termina o padrão
//!   ou vem antes de `/` (ou de `\/`). No fim, casa com tudo; antes de `/`, casa com zero
//!   ou mais pastas. Antes de `\/`, casa com qualquer sequência seguida de `/`, sem o
//!   caso de zero pastas (como no Git). Fora disso, `**` é um `*` comum.
//! - `\` torna literal o byte seguinte; um `\` no fim impede qualquer correspondência.
//! - Colchete sem fechamento ou classe `[:nome:]` desconhecida: o padrão nunca casa.
//! - Sem diferenciar maiúsculas (volume que não diferencia, Q3): só ASCII, como no Git.
//!   O texto é dobrado para minúsculas, assim como os bytes **não escapados** do padrão
//!   fora de colchetes; dentro de colchetes e depois de `\`, o byte do padrão fica como
//!   está (`[A]` e `\A` deixam de casar), e intervalos e `[:upper:]` aceitam a forma
//!   maiúscula do texto. São peculiaridades do Git, reproduzidas de propósito.
//! - Comparação em bytes, sem normalização Unicode.

/// Dobra de maiúsculas na comparação (Q3).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fold {
    /// O volume diferencia maiúsculas: bytes exatos.
    Sensitive,
    /// O volume não diferencia: ASCII sem diferenciar maiúsculas, como o `core.ignoreCase`.
    Insensitive,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum ClassItem {
    Byte(u8),
    Range(u8, u8),
    Named(Named),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Named {
    Alnum,
    Alpha,
    Blank,
    Cntrl,
    Digit,
    Graph,
    Lower,
    Print,
    Punct,
    Space,
    Upper,
    Xdigit,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Piece {
    /// Byte do padrão. `folds`: dobrado sem diferenciar maiúsculas (não escapado).
    Byte { b: u8, folds: bool },
    /// `?`
    Any,
    /// `[...]`
    Class { negated: bool, items: Vec<ClassItem> },
    /// `*`: qualquer sequência sem `/`.
    Star,
    /// `**` especial: qualquer sequência, inclusive com `/`.
    StarStar,
    /// `**/` especial: zero pastas, ou qualquer sequência seguida de `/` (a peça seguinte
    /// é sempre o `/`).
    StarStarSlash,
}

/// Padrão compilado. `None` em `pieces` quando o padrão nunca casa (colchete sem
/// fechamento, classe desconhecida, `\` no fim).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Glob {
    pieces: Option<Vec<Piece>>,
    /// Bytes que o texto precisa ter, no mínimo (descarte rápido).
    min_len: usize,
}

impl Glob {
    pub fn new(pattern: &[u8]) -> Glob {
        match compile(pattern) {
            Some(pieces) => {
                // O `/` depois de `**/` pode ser pulado (zero pastas): não conta.
                let skippable = pieces.iter().filter(|p| matches!(p, Piece::StarStarSlash)).count();
                let min_len = pieces.iter().filter(|p| !matches!(p, Piece::Star | Piece::StarStar | Piece::StarStarSlash)).count() - skippable;
                Glob { pieces: Some(pieces), min_len }
            }
            None => Glob { pieces: None, min_len: 0 },
        }
    }

    /// O texto inteiro casa com o padrão.
    pub fn matches(&self, text: &[u8], fold: Fold) -> bool {
        let Some(pieces) = &self.pieces else { return false };
        if text.len() < self.min_len {
            return false;
        }
        let n = pieces.len();
        // Estado de cada posição: NONE, LOOP (chegou ficando num `**/`) ou ENTERED (chegou
        // agora). O pulo de zero pastas do `**/` só vale na entrada (como o `dowild`, que
        // só tenta pular na posição em que o `**/` começa).
        let mut cur = vec![NONE; n + 1];
        let mut next = vec![NONE; n + 1];
        cur[0] = ENTERED;
        close(pieces, &mut cur);
        for &raw in text {
            let t = if fold == Fold::Insensitive { raw.to_ascii_lowercase() } else { raw };
            next.iter_mut().for_each(|s| *s = NONE);
            let mut any = false;
            for i in 0..n {
                if cur[i] == NONE {
                    continue;
                }
                let (stay, advance) = step(&pieces[i], t, fold);
                if stay {
                    next[i] = next[i].max(LOOP);
                    any = true;
                }
                if advance {
                    next[i + 1] = ENTERED;
                    any = true;
                }
            }
            if !any {
                return false;
            }
            close(pieces, &mut next);
            std::mem::swap(&mut cur, &mut next);
        }
        cur[n] != NONE
    }
}

const NONE: u8 = 0;
const LOOP: u8 = 1;
const ENTERED: u8 = 2;

/// Fecho das transições vazias: `*` e `**` podem casar com nada; `**/` pode casar com
/// nada antes do `/` e, só na entrada, pular a si e ao `/` seguinte (zero pastas).
fn close(pieces: &[Piece], states: &mut [u8]) {
    for i in 0..pieces.len() {
        if states[i] == NONE {
            continue;
        }
        match pieces[i] {
            Piece::Star | Piece::StarStar | Piece::StarStarSlash => states[i + 1] = ENTERED,
            _ => {}
        }
        if matches!(pieces[i], Piece::StarStarSlash) && states[i] == ENTERED {
            states[i + 2] = ENTERED;
        }
    }
}

/// (fica na peça, avança para a próxima) ao consumir o byte `t` (já dobrado).
fn step(piece: &Piece, t: u8, fold: Fold) -> (bool, bool) {
    match piece {
        Piece::Byte { b, folds } => {
            let p = if *folds && fold == Fold::Insensitive { b.to_ascii_lowercase() } else { *b };
            (false, p == t)
        }
        Piece::Any => (false, t != b'/'),
        Piece::Class { negated, items } => (false, t != b'/' && class_matches(items, t, fold) != *negated),
        Piece::Star => (t != b'/', false),
        Piece::StarStar | Piece::StarStarSlash => (true, false),
    }
}

fn class_matches(items: &[ClassItem], t: u8, fold: Fold) -> bool {
    let fold = fold == Fold::Insensitive;
    items.iter().any(|item| match *item {
        ClassItem::Byte(b) => b == t,
        ClassItem::Range(lo, hi) => (lo..=hi).contains(&t) || (fold && t.is_ascii_lowercase() && (lo..=hi).contains(&t.to_ascii_uppercase())),
        ClassItem::Named(n) => named_matches(n, t, fold),
    })
}

/// Classes do Git (`sane_ctype`): só ASCII.
fn named_matches(n: Named, t: u8, fold: bool) -> bool {
    match n {
        Named::Alnum => t.is_ascii_alphanumeric(),
        Named::Alpha => t.is_ascii_alphabetic(),
        Named::Blank => t == b' ' || t == b'\t',
        Named::Cntrl => t < 0x20 || t == 0x7f,
        Named::Digit => t.is_ascii_digit(),
        Named::Graph => (0x21..=0x7e).contains(&t),
        Named::Lower => t.is_ascii_lowercase(),
        Named::Print => (0x20..=0x7e).contains(&t),
        Named::Punct => t.is_ascii_punctuation(),
        Named::Space => matches!(t, b' ' | b'\t' | b'\n' | b'\r'),
        Named::Upper => t.is_ascii_uppercase() || (fold && t.is_ascii_lowercase()),
        Named::Xdigit => t.is_ascii_hexdigit(),
    }
}

fn compile(p: &[u8]) -> Option<Vec<Piece>> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < p.len() {
        match p[i] {
            b'\\' => {
                let b = *p.get(i + 1)?;
                out.push(Piece::Byte { b, folds: false });
                i += 2;
            }
            b'?' => {
                out.push(Piece::Any);
                i += 1;
            }
            b'*' => {
                let start = i;
                while i < p.len() && p[i] == b'*' {
                    i += 1;
                }
                let double = i - start >= 2;
                let after_slash = start == 0 || p[start - 1] == b'/';
                let rest = &p[i..];
                if double && after_slash && rest.is_empty() {
                    push_star(&mut out, Piece::StarStar);
                } else if double && after_slash && rest.first() == Some(&b'/') {
                    out.push(Piece::StarStarSlash);
                } else if double && after_slash && rest.starts_with(b"\\/") {
                    push_star(&mut out, Piece::StarStar);
                } else {
                    push_star(&mut out, Piece::Star);
                }
            }
            b'[' => {
                let (piece, next) = compile_class(p, i)?;
                out.push(piece);
                i = next;
            }
            b => {
                out.push(Piece::Byte { b, folds: true });
                i += 1;
            }
        }
    }
    Some(out)
}

/// Estrelas seguidas equivalem a uma só (a mais forte): reduz as peças sem mudar o que
/// casa.
fn push_star(out: &mut Vec<Piece>, piece: Piece) {
    match (out.last(), &piece) {
        (Some(Piece::StarStar), _) => {}
        (Some(Piece::Star), Piece::StarStar) => {
            out.pop();
            out.push(piece);
        }
        (Some(Piece::Star), Piece::Star) => {}
        _ => out.push(piece),
    }
}

/// Colchete a partir de `p[start] == '['`, como o laço do `dowild`. Devolve a peça e a
/// posição depois do `]`, ou `None` (o padrão nunca casa).
fn compile_class(p: &[u8], start: usize) -> Option<(Piece, usize)> {
    let mut i = start + 1;
    let mut c = *p.get(i)?;
    if c == b'^' {
        c = b'!';
    }
    let negated = c == b'!';
    if negated {
        i += 1;
        c = *p.get(i)?;
    }
    let mut items = Vec::new();
    // Byte anterior, para intervalos (zero depois de um intervalo ou de uma classe).
    let mut prev: u8 = 0;
    loop {
        // `c` é o byte em `p[i]`; o primeiro é tratado antes de procurar o `]`.
        let mut cur = c;
        if c == b'\\' {
            i += 1;
            cur = *p.get(i)?;
            items.push(ClassItem::Byte(cur));
        } else if c == b'-' && prev != 0 && p.get(i + 1).is_some_and(|&n| n != b']') {
            i += 1;
            let mut hi = p[i];
            if hi == b'\\' {
                i += 1;
                hi = *p.get(i)?;
            }
            items.push(ClassItem::Range(prev, hi));
            cur = 0;
        } else if c == b'[' && p.get(i + 1) == Some(&b':') {
            let s = i + 2;
            let mut j = s;
            while j < p.len() && p[j] != b']' {
                j += 1;
            }
            if j >= p.len() {
                return None;
            }
            if j < s + 1 || p[j - 1] != b':' {
                // Sem `:]`: o `[` é um byte comum do conjunto, e a leitura continua no `:`.
                items.push(ClassItem::Byte(b'['));
            } else {
                items.push(ClassItem::Named(named(&p[s..j - 1])?));
                i = j;
                cur = 0;
            }
        } else {
            items.push(ClassItem::Byte(c));
        }
        prev = cur;
        i += 1;
        c = *p.get(i)?;
        if c == b']' {
            return Some((Piece::Class { negated, items }, i + 1));
        }
    }
}

fn named(name: &[u8]) -> Option<Named> {
    Some(match name {
        b"alnum" => Named::Alnum,
        b"alpha" => Named::Alpha,
        b"blank" => Named::Blank,
        b"cntrl" => Named::Cntrl,
        b"digit" => Named::Digit,
        b"graph" => Named::Graph,
        b"lower" => Named::Lower,
        b"print" => Named::Print,
        b"punct" => Named::Punct,
        b"space" => Named::Space,
        b"upper" => Named::Upper,
        b"xdigit" => Named::Xdigit,
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn m(p: &str, t: &str) -> bool {
        Glob::new(p.as_bytes()).matches(t.as_bytes(), Fold::Sensitive)
    }

    #[test]
    fn basico() {
        assert!(m("a*b", "axxb"));
        assert!(!m("a*b", "a/b"));
        assert!(m("a/**/b", "a/b"));
        assert!(m("a/**/b", "a/x/y/b"));
        assert!(m("**/b", "b"));
        assert!(m("a/**", "a/x/y"));
        assert!(!m("**/?", ".gitignore"));
        assert!(m("**/?", "x/y"));
        assert!(!m("**/\\*", "target/star*"));
        assert!(!m("a/**", "a"));
        assert!(m("a**b", "axb"));
        assert!(!m("a**b", "a/b"));
        assert!(!m("e/**\\/f", "e/f"));
        assert!(m("e/**\\/f", "e/x/f"));
        assert!(m("[]a]", "]"));
        assert!(m("[!a]", "b"));
        assert!(!m("[!a]", "/"));
        assert!(!m("[a", "a"));
        assert!(!m("a\\", "a"));
        assert!(m("[[:digit:]x]", "x"));
        assert!(!m("[[:nada:]]", "n"));
    }
}
