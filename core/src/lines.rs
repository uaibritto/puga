//! Operações de linha (bloco 5): mover para cima ou para baixo, duplicar e apagar as
//! linhas abrangidas pela seleção.
//!
//! - Cada operação é uma única alteração do texto e uma única unidade de desfazer;
//!   refazer volta à seleção de depois da operação.
//! - As linhas são as exibidas. O terminador de cada linha (`\n` ou `\r\n`) fica no
//!   lugar: o que se move é o conteúdo, então um arquivo CRLF continua CRLF e a última
//!   linha continua sem quebra se não tinha.
//! - A linha vazia final (depois de uma quebra no fim do arquivo) não entra num bloco
//!   de várias linhas: mover ou apagar não tira a quebra final do arquivo.
//! - A seleção acompanha as linhas: cada ponta fica na mesma coluna (em bytes, limitada
//!   ao tamanho da linha) da linha para onde o conteúdo foi.

use crate::Document;
use crate::edit::{EditError, EditResult, Selection};

impl Document {
    /// Conteúdo da linha sem o `\r` de um `\r\n`, e o terminador (vazio na última).
    fn body_and_separator(&self, line: u64) -> (String, String) {
        let start = self.line_start(line);
        let mut end = self.line_content_end(line);
        let total = self.display_line_count();
        let next = if line + 1 < total { self.line_start(line + 1) } else { end };
        if next > end && end > start && self.rope.byte(end as usize - 1) == b'\r' {
            end -= 1;
        }
        let body: String = self.rope.byte_slice(start as usize..end as usize).chunks().collect();
        let sep: String = self.rope.byte_slice(end as usize..next as usize).chunks().collect();
        (body, sep)
    }

    /// Fim do conteúdo da linha, sem o `\r` de um `\r\n`.
    fn body_end(&self, line: u64) -> u64 {
        self.line_start(line) + self.body_and_separator(line).0.len() as u64
    }

    /// O arquivo termina com uma quebra (a última linha exibida é a vazia depois dela)?
    fn ends_with_newline(&self) -> bool {
        let len = self.rope.byte_len();
        len > 0 && self.rope.byte(len - 1) == b'\n'
    }

    /// Linhas do bloco: as abrangidas pela seleção, sem a linha vazia final quando o
    /// bloco tem outras linhas.
    pub fn line_block(&self) -> (u64, u64) {
        let (first, mut last) = self.selected_lines();
        let total = self.display_line_count();
        if self.ends_with_newline() && last + 1 == total && last > first {
            last -= 1;
        }
        (first, last)
    }

    /// Posição (linha, coluna em bytes) de um offset.
    fn line_column(&self, offset: u64) -> (u64, u64) {
        let line = self.rope.line_of_byte(offset as usize) as u64;
        (line, offset - self.line_start(line))
    }

    /// Offset da coluna `col` da linha `line`, limitada ao conteúdo e a um limite de
    /// caractere.
    fn offset_at(&self, line: u64, col: u64) -> u64 {
        let start = self.line_start(line);
        let mut o = start + col.min(self.body_end(line) - start);
        while !self.rope.is_char_boundary(o as usize) {
            o -= 1;
        }
        o
    }

    /// Troca o trecho `range` por `text` numa unidade de desfazer e põe a seleção que
    /// `place` calcula (no texto novo) a partir das posições antigas.
    fn line_edit(&mut self, range: std::ops::Range<u64>, text: &str, place: impl Fn(&Document, (u64, u64)) -> u64) -> Result<EditResult, EditError> {
        let sel = self.selection();
        let (a, h) = (self.line_column(sel.anchor), self.line_column(sel.head));
        self.end_undo_group();
        self.begin_undo_group();
        let result = self.edit(range, text);
        match result {
            Ok(r) => {
                let after = Selection { anchor: place(self, a), head: place(self, h) };
                self.end_undo_group_with_selection(after);
                Ok(r)
            }
            Err(e) => {
                self.end_undo_group();
                let _ = self.set_selection(sel.anchor, sel.head);
                Err(e)
            }
        }
    }

    /// Junta conteúdos com os terminadores dados (um a menos que os conteúdos).
    fn join(bodies: &[String], seps: &[String]) -> String {
        let mut out = String::new();
        for (i, b) in bodies.iter().enumerate() {
            out.push_str(b);
            if i < seps.len() {
                out.push_str(&seps[i]);
            }
        }
        out
    }

    /// Move as linhas do bloco uma linha para cima (`up`) ou para baixo. `None` se não
    /// há para onde mover (primeira linha, ou a próxima é a vazia final).
    pub fn move_lines(&mut self, up: bool) -> Option<EditResult> {
        let (first, last) = self.line_block();
        let total = self.display_line_count();
        let (from, to) = if up {
            if first == 0 {
                return None;
            }
            (first - 1, last)
        } else {
            let next = last + 1;
            if next >= total || (self.ends_with_newline() && next + 1 == total) {
                return None;
            }
            (first, next)
        };
        let parts: Vec<(String, String)> = (from..=to).map(|l| self.body_and_separator(l)).collect();
        let mut bodies: Vec<String> = parts.iter().map(|p| p.0.clone()).collect();
        let seps: Vec<String> = parts[..parts.len() - 1].iter().map(|p| p.1.clone()).collect();
        if up {
            bodies.rotate_left(1); // a linha de cima vai para o fim
        } else {
            bodies.rotate_right(1); // a linha de baixo vai para o começo
        }
        let text = Self::join(&bodies, &seps);
        let range = self.line_start(from)..self.body_end(to);
        self.line_edit(range, &text, |d, (line, col)| {
            let moved = if (first..=last).contains(&line) {
                if up { line - 1 } else { line + 1 }
            } else if up && line == from {
                last
            } else if !up && line == to {
                first
            } else {
                line
            };
            d.offset_at(moved, col)
        })
        .ok()
    }

    /// Duplica as linhas do bloco logo abaixo dele; a seleção passa para a cópia. Se o
    /// bloco termina na última linha do arquivo (sem quebra depois), a cópia é separada
    /// pela quebra das linhas vizinhas (a de dentro do bloco, ou a da linha de cima), ou
    /// por `\n` se o arquivo tem uma linha só; nunca percorre o documento inteiro.
    pub fn duplicate_lines(&mut self) -> Option<EditResult> {
        let (first, last) = self.line_block();
        let parts: Vec<(String, String)> = (first..=last).map(|l| self.body_and_separator(l)).collect();
        let bodies: Vec<String> = parts.iter().map(|p| p.0.clone()).collect();
        let seps: Vec<String> = parts[..parts.len() - 1].iter().map(|p| p.1.clone()).collect();
        let neighbour = || {
            seps.last().cloned().filter(|s| !s.is_empty()).or_else(|| (first > 0).then(|| self.body_and_separator(first - 1).1)).unwrap_or_else(|| "\n".to_string())
        };
        let tail_sep = parts.last().map(|p| p.1.clone()).filter(|s| !s.is_empty()).unwrap_or_else(neighbour);
        let at = self.body_end(last);
        let text = format!("{tail_sep}{}", Self::join(&bodies, &seps));
        let count = last - first + 1;
        self.line_edit(at..at, &text, |d, (line, col)| {
            // A cópia entra logo abaixo do bloco: o bloco vai para a cópia, e o que vem
            // depois desce junto.
            let moved = if line >= first { line + count } else { line };
            d.offset_at(moved, col)
        })
        .ok()
    }

    /// Apaga as linhas do bloco, com o terminador. O cursor fica na linha que ocupa o
    /// lugar delas, na mesma coluna (limitada).
    pub fn delete_lines(&mut self) -> Option<EditResult> {
        let (first, last) = self.line_block();
        let total = self.display_line_count();
        if self.rope.byte_len() == 0 {
            return None;
        }
        let head_col = self.line_column(self.selection().head).1;
        let (range, target) = if last + 1 < total {
            (self.line_start(first)..self.line_start(last + 1), first)
        } else if first > 0 {
            // O bloco vai até a última linha: some a quebra de antes dele.
            (self.body_end(first - 1)..self.rope.byte_len() as u64, first - 1)
        } else {
            (0..self.rope.byte_len() as u64, 0)
        };
        self.line_edit(range, "", |d, _| d.offset_at(target, head_col)).ok()
    }
}
