//! Busca e substituição no documento (bloco 4, D3).
//!
//! - Busca literal (sem expressões regulares: a dependência `regex` não foi autorizada).
//! - Roda sobre uma cópia instantânea da rope (`SearchSnapshot`, ADR 0001), em qualquer
//!   thread: o documento continua sendo editado enquanto a busca corre. A cópia guarda a
//!   revisão; o app descarta resultados de uma revisão antiga. Pode ser cancelada.
//! - Semântica (a mesma da busca de referência dos testes):
//!   - posições em bytes do texto (sem o BOM), sempre em limites de caractere;
//!   - comparação por caractere (code point), sem normalização: "é" composto e "e" +
//!     acento combinante são textos diferentes;
//!   - sem diferenciar maiúsculas: cada caractere é comparado pela sua minúscula simples
//!     (quando a minúscula é um único caractere; senão, ele mesmo);
//!   - palavra inteira: o caractere antes e o depois da ocorrência não são de palavra
//!     (letra, número ou `_`, como na navegação por palavra do app);
//!   - ocorrências sem sobreposição, da esquerda para a direita ("aa" em "aaaa": 0 e 2);
//!   - quebras de linha são caracteres comuns (`\n` encontra o `\n` de um `\r\n`).
//! - Substituir tudo: uma única unidade de desfazer, aplicada do fim para o começo.

use std::ops::Range;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use crop::Rope;

use crate::Document;
use crate::edit::{Bulk, EditError, EditResult, Selection};

/// O que procurar.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchQuery {
    pub needle: String,
    pub case_sensitive: bool,
    pub whole_word: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SearchError {
    /// Busca cancelada (o app desistiu dela).
    Cancelled,
    /// Texto de busca vazio.
    EmptyQuery,
}

/// Ocorrências encontradas numa revisão do documento.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchResults {
    pub revision: u64,
    /// Total de ocorrências (também além do limite).
    pub total: u64,
    /// As primeiras ocorrências, em ordem, até o limite pedido.
    pub ranges: Vec<Range<u64>>,
}

/// Cópia instantânea para busca: barata de criar, imutável, usável em outra thread.
#[derive(Clone)]
pub struct SearchSnapshot {
    rope: Rope,
    revision: u64,
    cancelled: Arc<AtomicBool>,
}

impl Document {
    /// Cópia instantânea do texto para buscar fora da thread principal.
    pub fn search_snapshot(&self) -> SearchSnapshot {
        SearchSnapshot { rope: self.rope.clone(), revision: self.revision(), cancelled: Arc::default() }
    }
}

/// Minúscula simples de um caractere (ele mesmo se a minúscula tiver mais de um).
#[inline]
fn fold(c: char) -> char {
    if c.is_ascii() {
        return c.to_ascii_lowercase();
    }
    let mut l = c.to_lowercase();
    match (l.next(), l.next()) {
        (Some(a), None) => a,
        _ => c,
    }
}

#[inline]
fn is_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// Busca por KMP. Diferenciando maiúsculas, sobre os bytes (uma agulha UTF-8 válida
/// só casa em limites de caractere); sem diferenciar, sobre os caracteres dobrados. O
/// KMP acha todas as ocorrências, inclusive sobrepostas, em ordem; o filtro aceita, em
/// ordem, a primeira válida (palavra inteira) que começa depois do fim da última aceita.
/// É exatamente a busca ingênua da esquerda para a direita.
struct Matcher {
    /// Agulha em caracteres dobrados (sem diferenciar maiúsculas).
    chars: Vec<char>,
    /// Agulha em bytes (diferenciando maiúsculas).
    bytes: Vec<u8>,
    /// Tabela de prefixo do KMP (da agulha usada).
    fail: Vec<usize>,
    case_sensitive: bool,
    whole_word: bool,
}

fn prefix_table<T: PartialEq>(needle: &[T]) -> Vec<usize> {
    let mut fail = vec![0; needle.len()];
    let mut k = 0;
    for i in 1..needle.len() {
        while k > 0 && needle[i] != needle[k] {
            k = fail[k - 1];
        }
        if needle[i] == needle[k] {
            k += 1;
        }
        fail[i] = k;
    }
    fail
}

/// Caractere que termina em `at` (antes) e o que começa em `at` (depois); `at` é um
/// limite de caractere.
fn char_before(rope: &Rope, at: u64) -> Option<char> {
    if at == 0 {
        return None;
    }
    let mut a = at.saturating_sub(4) as usize;
    while !rope.is_char_boundary(a) {
        a += 1;
    }
    rope.byte_slice(a..at as usize).chars().next_back()
}

fn char_after(rope: &Rope, at: u64) -> Option<char> {
    let len = rope.byte_len();
    if at as usize >= len {
        return None;
    }
    let mut b = (at as usize + 4).min(len);
    while !rope.is_char_boundary(b) {
        b -= 1;
    }
    rope.byte_slice(at as usize..b).chars().next()
}

impl Matcher {
    fn new(q: &SearchQuery) -> Result<Matcher, SearchError> {
        if q.needle.is_empty() {
            return Err(SearchError::EmptyQuery);
        }
        let (chars, bytes, fail) = if q.case_sensitive {
            let b = q.needle.as_bytes().to_vec();
            let f = prefix_table(&b);
            (Vec::new(), b, f)
        } else {
            let c: Vec<char> = q.needle.chars().map(fold).collect();
            let f = prefix_table(&c);
            (c, Vec::new(), f)
        };
        Ok(Matcher { chars, bytes, fail, case_sensitive: q.case_sensitive, whole_word: q.whole_word })
    }

    /// Ocorrências que começam em `start..end` (offsets de byte em limites de
    /// caractere), em ordem, até `found` devolver `false`.
    fn scan(&self, rope: &Rope, start: u64, end: u64, cancel: &AtomicBool, found: impl FnMut(u64, u64) -> bool) -> Result<(), SearchError> {
        if self.case_sensitive { self.scan_bytes(rope, start, end, cancel, found) } else { self.scan_chars(rope, start, end, cancel, found) }
    }

    fn scan_bytes(&self, rope: &Rope, start: u64, end: u64, cancel: &AtomicBool, mut found: impl FnMut(u64, u64) -> bool) -> Result<(), SearchError> {
        let needle = &self.bytes;
        let n = needle.len();
        let first = needle[0];
        let mut k = 0usize;
        let mut last_end = start;
        let mut base = start;
        let len = rope.byte_len() as u64;
        // Uma ocorrência que começa antes de `end` pode terminar até n bytes depois.
        let mut stop = end.saturating_add(n as u64).min(len);
        while !rope.is_char_boundary(stop as usize) {
            stop += 1;
        }
        for chunk in rope.byte_slice(start as usize..stop as usize).chunks() {
            if cancel.load(Ordering::Relaxed) {
                return Err(SearchError::Cancelled);
            }
            let b = chunk.as_bytes();
            let mut i = 0usize;
            while i < b.len() {
                if k == 0 {
                    // Pula direto para o próximo primeiro byte da agulha.
                    match b[i..].iter().position(|&x| x == first) {
                        Some(p) => i += p,
                        None => break,
                    }
                }
                let x = b[i];
                while k > 0 && x != needle[k] {
                    k = self.fail[k - 1];
                }
                if x == needle[k] {
                    k += 1;
                }
                i += 1;
                if k < n {
                    continue;
                }
                k = self.fail[n - 1];
                let e = base + i as u64;
                let s = e - n as u64;
                if s >= end {
                    return Ok(());
                }
                if s < last_end {
                    continue;
                }
                if self.whole_word {
                    // Vizinhos lidos do próprio pedaço quando possível (rápido); na
                    // borda do pedaço, da rope.
                    let (ls, le) = (s.wrapping_sub(base) as usize, i);
                    let before = if s > base && ls <= b.len() { chunk[..ls].chars().next_back() } else { char_before(rope, s) };
                    let after = if le < b.len() { chunk[le..].chars().next() } else { char_after(rope, e) };
                    if before.is_some_and(is_word) || after.is_some_and(is_word) {
                        continue;
                    }
                }
                last_end = e;
                if !found(s, e) {
                    return Ok(());
                }
            }
            base += b.len() as u64;
        }
        Ok(())
    }

    fn scan_chars(&self, rope: &Rope, start: u64, end: u64, cancel: &AtomicBool, mut found: impl FnMut(u64, u64) -> bool) -> Result<(), SearchError> {
        let needle = &self.chars;
        let n = needle.len();
        // Anel com o offset do início dos últimos n caracteres.
        let mut ring: Vec<u64> = vec![0; n];
        let mut k = 0usize;
        let mut offset = start;
        let mut i = 0usize; // caracteres vistos
        let mut last_end = start;
        for chunk in rope.byte_slice(start as usize..).chunks() {
            if cancel.load(Ordering::Relaxed) {
                return Err(SearchError::Cancelled);
            }
            for c in chunk.chars() {
                ring[i % n] = offset;
                i += 1;
                offset += c.len_utf8() as u64;
                let fc = fold(c);
                while k > 0 && fc != needle[k] {
                    k = self.fail[k - 1];
                }
                if fc == needle[k] {
                    k += 1;
                }
                if k < n {
                    continue;
                }
                k = self.fail[n - 1];
                let s = ring[i % n];
                let e = offset;
                if s >= end {
                    return Ok(());
                }
                if s < last_end {
                    continue;
                }
                if self.whole_word && (char_before(rope, s).is_some_and(is_word) || char_after(rope, e).is_some_and(is_word)) {
                    continue;
                }
                last_end = e;
                if !found(s, e) {
                    return Ok(());
                }
            }
        }
        Ok(())
    }
}

impl SearchSnapshot {
    pub fn revision(&self) -> u64 {
        self.revision
    }

    /// Pede o cancelamento das buscas em andamento nesta cópia.
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }

    /// Todas as ocorrências (até `limit` guardadas; o total conta todas).
    pub fn find_all(&self, q: &SearchQuery, limit: usize) -> Result<SearchResults, SearchError> {
        let m = Matcher::new(q)?;
        let mut ranges = Vec::new();
        let mut total = 0u64;
        m.scan(&self.rope, 0, self.rope.byte_len() as u64, &self.cancelled, |s, e| {
            total += 1;
            if ranges.len() < limit {
                ranges.push(s..e);
            }
            true
        })?;
        Ok(SearchResults { revision: self.revision, total, ranges })
    }

    /// Próxima ocorrência que começa em `from` ou depois (ou a última que começa antes
    /// de `from`, para trás), dando a volta no documento se `wrap`. `from` tem de ser um
    /// limite de caractere (é arredondado para baixo se não for).
    pub fn find_next(&self, q: &SearchQuery, from: u64, backwards: bool, wrap: bool) -> Result<Option<Range<u64>>, SearchError> {
        let m = Matcher::new(q)?;
        let len = self.rope.byte_len() as u64;
        let mut from = from.min(len);
        while !self.rope.is_char_boundary(from as usize) {
            from -= 1;
        }
        let first_in = |a: u64, b: u64| -> Result<Option<Range<u64>>, SearchError> {
            let mut hit = None;
            m.scan(&self.rope, a, b, &self.cancelled, |s, e| {
                hit = Some(s..e);
                false
            })?;
            Ok(hit)
        };
        let last_in = |a: u64, b: u64| -> Result<Option<Range<u64>>, SearchError> {
            let mut hit = None;
            m.scan(&self.rope, a, b, &self.cancelled, |s, e| {
                hit = Some(s..e);
                true
            })?;
            Ok(hit)
        };
        // Começar a varredura no meio pode perder uma ocorrência que só seria
        // rejeitada (ou aceita) por sobreposição com outra antes de `from`; a busca
        // ingênua de referência começa em `from` do mesmo jeito.
        if !backwards {
            let hit = first_in(from, len)?;
            if hit.is_some() || !wrap { Ok(hit) } else { first_in(0, from) }
        } else {
            let hit = last_in(0, from)?;
            if hit.is_some() || !wrap { Ok(hit) } else { last_in(from, len) }
        }
    }
}

/// Por que substituir falhou. Em todos os casos, nada mudou.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReplaceError {
    /// O documento mudou depois da busca: as posições não valem mais.
    StaleRevision { expected: u64, actual: u64 },
    /// Intervalos fora de ordem ou sobrepostos.
    Unordered,
    Edit(EditError),
}

/// Resultado de substituir várias ocorrências.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReplaceSummary {
    pub count: u64,
    pub revision: u64,
    /// Primeira linha alterada.
    pub first_line: u64,
    /// A mudança como um único trecho (para invalidar só o necessário); nil sem trocas.
    pub edit: Option<EditResult>,
}

impl Document {
    /// Substitui os intervalos `ranges` (da busca na revisão `expected_revision`, em
    /// ordem, sem sobreposição) por `text`, numa única unidade de desfazer. Valida tudo
    /// antes de mudar qualquer coisa. Depois, o cursor fica no fim da primeira troca.
    pub fn replace_ranges(&mut self, ranges: &[Range<u64>], text: &str, expected_revision: u64) -> Result<ReplaceSummary, ReplaceError> {
        if self.revision() != expected_revision {
            return Err(ReplaceError::StaleRevision { expected: expected_revision, actual: self.revision() });
        }
        let len = self.rope.byte_len() as u64;
        let mut last_end = 0u64;
        for r in ranges {
            if r.start > r.end || r.start < last_end {
                return Err(ReplaceError::Unordered);
            }
            for o in [r.start, r.end] {
                if o > len {
                    return Err(ReplaceError::Edit(EditError::OutOfBounds { offset: o, len }));
                }
                if !self.rope.is_char_boundary(o as usize) {
                    return Err(ReplaceError::Edit(EditError::NotCharBoundary { offset: o }));
                }
            }
            last_end = r.end;
        }
        let Some(first) = ranges.first() else {
            return Ok(ReplaceSummary { count: 0, revision: self.revision(), first_line: 0, edit: None });
        };
        let first_line = self.rope.line_of_byte(first.start as usize) as u64;
        let before_sel = self.selection();
        let before = self.rope.clone();
        self.endings.set(None); // trocas direto na rope: recontar na próxima consulta
        self.syntax_reset(); // várias trocas de uma vez: parse do zero (ADR 0004)
        let mut size = 0usize;
        // Do fim para o começo: as posições de antes continuam valendo.
        for r in ranges.iter().rev() {
            self.rope.replace(r.start as usize..r.end as usize, text);
            size += (r.end - r.start) as usize + text.len();
        }
        let last = ranges.last().map_or(first.end, |r| r.end) as usize;
        let delta = ranges.len() as i64 * text.len() as i64 - ranges.iter().map(|r| (r.end - r.start) as i64).sum::<i64>();
        let bulk = Bulk { before, after: self.rope.clone(), start: first.start as usize, old_end: last, new_end: (last as i64 + delta) as usize, size };
        let after_sel = Selection::caret(first.start + text.len() as u64);
        let edit = self.push_bulk(bulk, before_sel, after_sel);
        Ok(ReplaceSummary { count: ranges.len() as u64, revision: self.revision(), first_line, edit: Some(edit) })
    }
}
