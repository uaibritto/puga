//! Indentação (bloco 4, D4).
//!
//! - Detecção do estilo do arquivo (tabs ou espaços, e a largura) por amostragem das
//!   primeiras linhas: nunca percorre o documento inteiro.
//! - Indentar e desindentar as linhas de um bloco numa única unidade de desfazer, com a
//!   seleção cobrindo as linhas depois da operação (decisão do fundador, D4).
//! - Linhas são as exibidas (terminadas por `\n`; o `\r` de um `\r\n` fica no fim da
//!   linha e não é tocado).

use crate::Document;
use crate::edit::{EditResult, Selection};

/// Linhas e bytes examinados na detecção.
const SAMPLE_LINES: u64 = 2000;
const SAMPLE_BYTES: usize = 256 << 10;

/// Estilo de indentação: um tab, ou `width` espaços por nível.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Indentation {
    pub use_tabs: bool,
    /// Espaços por nível (2, 4 ou 8). Com tabs, é quantos espaços iniciais ⇧Tab tira de
    /// uma linha indentada com espaços.
    pub width: u8,
}

impl Indentation {
    /// Sem indentação no arquivo: um tab por nível (como o Tab sem seleção, E3).
    pub const DEFAULT: Indentation = Indentation { use_tabs: true, width: 4 };

    /// Texto de um nível.
    pub fn unit(&self) -> String {
        if self.use_tabs { "\t".into() } else { " ".repeat(self.width as usize) }
    }
}

impl Document {
    /// Estilo de indentação, pela amostra das primeiras linhas: tabs se a maioria das
    /// linhas indentadas começa com tab; senão espaços, com a largura igual à diferença
    /// de indentação mais comum entre linhas vizinhas (2, 4 ou 8).
    pub fn detect_indentation(&self) -> Indentation {
        let total = self.display_line_count();
        let (mut tab_lines, mut space_lines) = (0u64, 0u64);
        let mut deltas = [0u64; 9]; // diferenças de 1 a 8 espaços
        let mut previous: Option<usize> = None;
        let mut scanned = 0usize;
        for i in 0..total.min(SAMPLE_LINES) {
            let Some(line) = self.display_line(i) else { break };
            scanned += line.byte_len() + 1;
            if scanned > SAMPLE_BYTES {
                break;
            }
            let mut spaces = 0usize;
            let mut first_tab = false;
            let mut blank = true;
            for (k, b) in line.bytes().enumerate() {
                match b {
                    b' ' => spaces += 1,
                    b'\t' if k == 0 => {
                        first_tab = true;
                        break;
                    }
                    b'\r' => break,
                    _ => {
                        blank = false;
                        break;
                    }
                }
                if spaces > 64 {
                    break;
                }
            }
            if first_tab {
                tab_lines += 1;
                previous = None;
                continue;
            }
            if blank {
                continue; // linha vazia ou só com espaços: não conta
            }
            // Um espaço só costuma ser alinhamento (" * " de comentários), não nível.
            if spaces >= 2 {
                space_lines += 1;
            }
            if let Some(p) = previous {
                let d = spaces.abs_diff(p);
                if (1..=8).contains(&d) {
                    deltas[d] += 1;
                }
            }
            previous = Some(spaces);
        }
        if tab_lines == 0 && space_lines == 0 {
            return Indentation::DEFAULT;
        }
        if tab_lines >= space_lines {
            return Indentation { use_tabs: true, width: 4 };
        }
        // Largura: a diferença mais comum entre 2, 4 e 8 (empate: 4).
        let width = [4u8, 2, 8].into_iter().max_by_key(|&w| (deltas[w as usize], w == 4)).filter(|&w| deltas[w as usize] > 0).unwrap_or(4);
        Indentation { use_tabs: false, width }
    }

    /// Linhas abrangidas pela seleção: da linha do início à do fim; um fim no começo de
    /// uma linha (coluna 0) não inclui essa linha, se a seleção começa antes dela.
    pub fn selected_lines(&self) -> (u64, u64) {
        let r = self.selection().range();
        let first = self.rope.line_of_byte(r.start as usize) as u64;
        let mut last = self.rope.line_of_byte(r.end as usize) as u64;
        if last > first && self.line_start(last) == r.end {
            last -= 1;
        }
        (first, last)
    }

    pub(crate) fn line_start(&self, line: u64) -> u64 {
        if (line as usize) < self.rope.line_len() { self.rope.byte_of_line(line as usize) as u64 } else { self.rope.byte_len() as u64 }
    }

    /// Fim do conteúdo da linha (antes do `\n`; um `\r` final fica dentro).
    pub(crate) fn line_content_end(&self, line: u64) -> u64 {
        self.line_start(line) + self.display_line(line).map_or(0, |l| l.byte_len() as u64)
    }

    /// Indenta (ou desindenta, com `outdent`) as linhas `first..=last` em um nível de
    /// `style`, numa única unidade de desfazer. Indentar não mexe em linhas vazias;
    /// desindentar tira um tab inicial ou até `width` espaços iniciais. Depois, a
    /// seleção cobre as linhas inteiras (do início da primeira ao fim da última), na
    /// mesma direção de antes (se nada mudou, a seleção não muda). Devolve as alterações, da última linha para a primeira
    /// (vazio: nada mudou e nenhuma unidade de desfazer foi criada).
    pub fn indent_lines(&mut self, first: u64, last: u64, outdent: bool, style: Indentation) -> Vec<EditResult> {
        let total = self.display_line_count();
        if total == 0 || first > last || first >= total {
            return Vec::new();
        }
        let last = last.min(total - 1);
        let backwards = self.selection().head < self.selection().anchor;
        let unit = style.unit();
        let mut changed = Vec::new();
        self.end_undo_group();
        self.begin_undo_group();
        // Da última para a primeira: as posições das de cima continuam valendo.
        for line in (first..=last).rev() {
            let start = self.line_start(line);
            let content = self.line_content_end(line) - start;
            if outdent {
                let mut remove = 0u64;
                let mut bytes = self.rope.byte_slice(start as usize..(start + content) as usize).bytes();
                match bytes.next() {
                    Some(b'\t') => remove = 1,
                    Some(b' ') => {
                        remove = 1;
                        while remove < style.width as u64 && bytes.next() == Some(b' ') {
                            remove += 1;
                        }
                    }
                    _ => {}
                }
                if remove > 0
                    && let Ok(r) = self.edit(start..start + remove, "")
                {
                    changed.push(r);
                }
            } else {
                let only_cr = content == 1 && self.rope.byte(start as usize) == b'\r';
                if content > 0
                    && !only_cr
                    && let Ok(r) = self.edit(start..start, &unit)
                {
                    changed.push(r);
                }
            }
        }
        let (a, b) = (self.line_start(first), self.line_content_end(last));
        let sel = if backwards { Selection { anchor: b, head: a } } else { Selection { anchor: a, head: b } };
        if changed.is_empty() {
            self.end_undo_group(); // grupo vazio: descartado; a seleção fica como estava
        } else {
            self.end_undo_group_with_selection(sel);
        }
        changed
    }

    /// Indentação no início da linha do cursor, até o cursor (para o Enter repetir).
    pub fn leading_indentation(&self) -> String {
        let at = self.selection().range().start;
        let line = self.rope.line_of_byte(at as usize) as u64;
        let start = self.line_start(line);
        let mut out = String::new();
        for b in self.rope.byte_slice(start as usize..at as usize).bytes() {
            match b {
                b' ' | b'\t' => out.push(b as char),
                _ => break,
            }
        }
        out
    }
}

/// Par de um caractere de abertura de bloco.
fn closer_of(open: char) -> Option<char> {
    match open {
        '{' => Some('}'),
        '[' => Some(']'),
        '(' => Some(')'),
        _ => None,
    }
}

fn is_closer(c: char) -> bool {
    matches!(c, '}' | ']' | ')')
}

/// Tira um nível do fim de uma indentação: um tab, ou até `width` espaços.
fn dedent(indent: &str, style: Indentation) -> String {
    if let Some(rest) = indent.strip_suffix('\t') {
        return rest.to_string();
    }
    let spaces = indent.len() - indent.trim_end_matches(' ').len();
    let remove = spaces.min(style.width as usize);
    indent[..indent.len() - remove].to_string()
}

impl Document {
    /// Enter com indentação automática (D4), numa única unidade de desfazer. A seleção
    /// é substituída pela quebra `newline` e pela indentação da nova linha:
    /// - a indentação da linha até o cursor é repetida;
    /// - se o texto antes do cursor termina (ignorando espaços) em `{`, `[` ou `(`, a
    ///   nova linha ganha um nível a mais, no estilo detectado do arquivo;
    /// - se, além disso, o texto depois do cursor começa (ignorando espaços) com o par
    ///   de fechamento, o fechamento desce para a linha seguinte, no nível de antes, e o
    ///   cursor fica na linha do meio, um nível dentro (os espaços entre os dois somem);
    /// - se o texto depois do cursor começa com `}`, `]` ou `)` e há texto (não só
    ///   espaços) antes do cursor na linha, o fechamento desce um nível para fora.
    ///
    /// Devolve a alteração; o cursor fica no fim da indentação da linha nova.
    pub fn insert_newline(&mut self, newline: &str) -> Result<EditResult, crate::edit::EditError> {
        let r = self.selection().range();
        let line = self.rope.line_of_byte(r.start as usize) as u64;
        let start = self.line_start(line);
        let end_line = self.rope.line_of_byte(r.end as usize) as u64;
        let end = self.line_content_end(end_line).max(r.end);
        // Só os bytes necessários em volta do cursor (uma linha pode ter 100 MiB): a
        // indentação do começo da linha, os espaços antes do cursor e o caractere antes
        // deles, os espaços depois e o caractere depois deles.
        let is_ws = |b: u8| b == b' ' || b == b'\t';
        let mut base_len = 0u64;
        for b in self.rope.byte_slice(start as usize..r.start as usize).bytes() {
            if !is_ws(b) {
                break;
            }
            base_len += 1;
        }
        let base: String = self.rope.byte_slice(start as usize..(start + base_len) as usize).chunks().collect();
        let mut content_end = r.start; // fim do texto antes do cursor, sem os espaços
        while content_end > start + base_len && is_ws(self.rope.byte(content_end as usize - 1)) {
            content_end -= 1;
        }
        let has_content = content_end > start + base_len;
        let last_before = if has_content {
            let mut a = content_end - 1;
            while !self.rope.is_char_boundary(a as usize) {
                a -= 1;
            }
            self.rope.byte_slice(a as usize..content_end as usize).chars().next()
        } else {
            None
        };
        let mut after_start = r.end; // primeiro byte depois do cursor que não é espaço
        while after_start < end && is_ws(self.rope.byte(after_start as usize)) {
            after_start += 1;
        }
        let first_after = if after_start < end { self.rope.byte_slice(after_start as usize..end as usize).chars().next() } else { None };
        let opener = last_before.filter(|c| closer_of(*c).is_some());
        let closer = first_after.filter(|c| is_closer(*c));

        let (mut from, mut to) = (r.start, r.end);
        let text: String;
        let caret: usize;
        if let Some(o) = opener {
            let style = self.detect_indentation();
            let inner = format!("{base}{}", style.unit());
            // Os espaços em volta do cursor (entre a abertura e o resto) somem.
            from = content_end;
            to = after_start;
            if closer == closer_of(o) {
                text = format!("{newline}{inner}{newline}{base}");
                caret = newline.len() + inner.len();
            } else {
                text = format!("{newline}{inner}");
                caret = text.len();
            }
        } else if closer.is_some() && has_content {
            let style = self.detect_indentation();
            to = after_start;
            from = content_end;
            text = format!("{newline}{}", dedent(&base, style));
            caret = text.len();
        } else {
            text = format!("{newline}{base}");
            caret = text.len();
        }
        let before_sel = self.selection();
        self.end_undo_group();
        self.begin_undo_group();
        let result = self.edit(from..to, &text);
        let sel = Selection::caret(from + caret as u64);
        if result.is_ok() {
            self.end_undo_group_with_selection(sel);
        } else {
            self.end_undo_group();
            let _ = self.set_selection(before_sel.anchor, before_sel.head);
        }
        result
    }

    /// Digitar `}`, `]` ou `)` numa linha que até o cursor só tem indentação tira um nível
    /// dela (fechamento de bloco), numa única unidade de desfazer. Devolve `None` (nada
    /// feito) se não for o caso: o caractere segue a digitação normal.
    pub fn type_closer(&mut self, ch: char) -> Option<EditResult> {
        if !is_closer(ch) || !self.selection().is_empty() {
            return None;
        }
        let at = self.selection().head;
        let line = self.rope.line_of_byte(at as usize) as u64;
        let start = self.line_start(line);
        // Só indentação até o cursor? (Para no primeiro byte que não é espaço.)
        if at == start || self.rope.byte_slice(start as usize..at as usize).bytes().any(|b| b != b' ' && b != b'\t') {
            return None;
        }
        let before: String = self.rope.byte_slice(start as usize..at as usize).chunks().collect();
        let style = self.detect_indentation();
        let text = format!("{}{ch}", dedent(&before, style));
        self.end_undo_group();
        self.begin_undo_group();
        let result = self.edit(start..at, &text).ok();
        let sel = Selection::caret(start + text.len() as u64);
        self.end_undo_group_with_selection(sel);
        result
    }
}
