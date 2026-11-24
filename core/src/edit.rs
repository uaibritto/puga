//! Núcleo de edição (bloco 3, E1).
//!
//! - Offsets em bytes do texto, **sem o BOM** (o BOM é preservado à parte e volta
//!   intacto ao salvar).
//! - Toda edição é validada antes de mudar qualquer coisa: fora do texto ou fora de
//!   um limite de caractere é recusado com erro tipado, sem efeito.
//! - A seleção (âncora e cabeça) mora no núcleo. Os movimentos por `Character`,
//!   palavra e linha são calculados no Swift e chegam aqui como offsets.
//! - Desfazer por transações: cada edição é uma unidade, ou várias edições entre
//!   `begin_undo_group` e `end_undo_group`. A política de agrupamento da digitação é
//!   do app (E4). "Modificado" é a posição no histórico ≠ posição salva: desfazer até
//!   o ponto salvo volta a "não modificado".

use std::ops::Range;

use crate::Document;

/// Seleção em offsets de byte. `anchor == head` é um cursor.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Selection {
    pub anchor: u64,
    pub head: u64,
}

impl Selection {
    pub fn caret(at: u64) -> Self {
        Selection { anchor: at, head: at }
    }
    pub fn range(&self) -> Range<u64> {
        self.anchor.min(self.head)..self.anchor.max(self.head)
    }
    pub fn is_empty(&self) -> bool {
        self.anchor == self.head
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EditError {
    /// Offset além do fim do texto.
    OutOfBounds { offset: u64, len: u64 },
    /// Offset no meio de um caractere UTF-8.
    NotCharBoundary { offset: u64 },
    /// Início depois do fim.
    InvalidRange { start: u64, end: u64 },
}

/// O que uma alteração mudou, para invalidar só o necessário (E5).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EditResult {
    /// Revisão do documento depois da alteração.
    pub revision: u64,
    pub start: u64,
    pub removed_len: u64,
    pub inserted_len: u64,
    /// Primeira linha exibida afetada.
    pub first_line: u64,
    pub removed_line_breaks: u64,
    pub inserted_line_breaks: u64,
}

#[derive(Debug, Clone)]
struct Change {
    start: usize,
    removed: String,
    inserted: String,
}

/// Muitas trocas de uma vez (substituir tudo, D3): guarda o texto antes e depois (cópias
/// da rope, que compartilham o que não mudou) em vez de cada troca. Desfazer e refazer
/// trocam a rope inteira, em tempo constante, e descrevem a mudança como um único
/// trecho `start..old_end` → `start..new_end`.
#[derive(Clone)]
pub(crate) struct Bulk {
    pub(crate) before: crop::Rope,
    pub(crate) after: crop::Rope,
    pub(crate) start: usize,
    pub(crate) old_end: usize,
    pub(crate) new_end: usize,
    /// Bytes de texto trocados (removidos + inseridos), para o limite do histórico.
    pub(crate) size: usize,
}

impl std::fmt::Debug for Bulk {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Bulk({}..{} → ..{})", self.start, self.old_end, self.new_end)
    }
}

#[derive(Debug, Clone)]
struct Transaction {
    id: u64,
    changes: Vec<Change>,
    bulk: Option<Bulk>,
    before: Selection,
    after: Selection,
}

impl Change {
    fn size(&self) -> usize {
        self.removed.len() + self.inserted.len()
    }
}

impl Transaction {
    fn size(&self) -> usize {
        self.changes.iter().map(Change::size).sum::<usize>() + self.bulk.as_ref().map_or(0, |b| b.size)
    }
    fn is_empty(&self) -> bool {
        self.changes.is_empty() && self.bulk.is_none()
    }
}

/// Limite padrão do histórico (desfazer + refazer), em bytes de texto guardado.
/// Parâmetro operacional (bloco 3, E4): ao passar dele, as unidades mais antigas são
/// descartadas; a mais recente é sempre mantida, para que uma operação grande possa
/// ser desfeita mesmo sozinha acima do limite.
pub const HISTORY_LIMIT_BYTES: u64 = 64 << 20;

#[derive(Debug, Default)]
pub(crate) struct EditState {
    selection: Selection,
    revision: u64,
    undo: Vec<Transaction>,
    redo: Vec<Transaction>,
    /// Grupo aberto: está no topo de `undo` e recebe as próximas edições.
    group_open: bool,
    next_id: u64,
    /// Identificador do estado salvo (0 = como foi aberto).
    saved_id: u64,
    /// Bytes de texto guardados em `undo` + `redo`.
    history_bytes: usize,
    /// Limite do histórico; 0 = `HISTORY_LIMIT_BYTES`.
    history_limit: usize,
    /// Unidades descartadas pelo limite (informativo).
    dropped: u64,
    /// Estado na base de `undo` depois de descartes: o resultado da última unidade
    /// descartada (0 = como foi aberto). Com `undo` vazio, o estado atual é este.
    base_id: u64,
}

impl EditState {
    /// Estado atual: a última transação com alterações (um grupo aberto e ainda
    /// vazio não conta como modificação).
    fn current_id(&self) -> u64 {
        self.undo.iter().rev().find(|t| !t.is_empty()).map_or(self.base_id, |t| t.id)
    }
    pub(crate) fn mark_saved(&mut self) {
        self.saved_id = self.current_id();
    }
    /// O texto atual não corresponde a nenhum estado salvo (documento recuperado após
    /// falha, D2): fica modificado até salvar, mesmo sem histórico de desfazer.
    pub(crate) fn mark_unsaved(&mut self) {
        self.saved_id = u64::MAX;
    }
}

impl Document {
    pub fn selection(&self) -> Selection {
        self.edit.selection
    }

    /// Revisão atual (aumenta a cada alteração, inclusive desfazer e refazer).
    pub fn revision(&self) -> u64 {
        self.edit.revision
    }

    /// O texto difere do último estado salvo (ou aberto)?
    pub fn is_modified(&self) -> bool {
        self.edit.current_id() != self.edit.saved_id
    }

    pub fn can_undo(&self) -> bool {
        self.edit.undo.last().is_some_and(|t| !t.is_empty())
    }

    pub fn can_redo(&self) -> bool {
        !self.edit.redo.is_empty()
    }

    fn check_offset(&self, offset: u64) -> Result<usize, EditError> {
        let len = self.rope.byte_len() as u64;
        if offset > len {
            return Err(EditError::OutOfBounds { offset, len });
        }
        if !self.rope.is_char_boundary(offset as usize) {
            return Err(EditError::NotCharBoundary { offset });
        }
        Ok(offset as usize)
    }

    pub fn set_selection(&mut self, anchor: u64, head: u64) -> Result<(), EditError> {
        self.check_offset(anchor)?;
        self.check_offset(head)?;
        self.edit.selection = Selection { anchor, head };
        Ok(())
    }

    /// Substitui os bytes `range` por `text`. Depois, a seleção é um cursor no fim do
    /// texto inserido.
    pub fn edit(&mut self, range: Range<u64>, text: &str) -> Result<EditResult, EditError> {
        if range.start > range.end {
            return Err(EditError::InvalidRange { start: range.start, end: range.end });
        }
        let start = self.check_offset(range.start)?;
        let end = self.check_offset(range.end)?;
        let before = self.edit.selection;
        let removed: String = self.rope.byte_slice(start..end).chunks().collect();
        let result = self.apply(start, end - start, text);
        let after = Selection::caret((start + text.len()) as u64);
        self.edit.selection = after;
        let change = Change { start, removed, inserted: text.to_string() };
        if self.edit.group_open {
            self.edit.history_bytes += change.size();
            let t = self.edit.undo.last_mut().expect("grupo aberto está no topo");
            t.changes.push(change);
            t.after = after;
        } else {
            self.edit.history_bytes += change.size();
            self.push_transaction(vec![change], before, after);
        }
        let redo_bytes: usize = self.edit.redo.iter().map(Transaction::size).sum();
        self.edit.history_bytes -= redo_bytes;
        self.edit.redo.clear();
        self.enforce_history_limit();
        Ok(result)
    }

    /// Substitui a seleção por `text` (digitar, colar, apagar a seleção com "").
    pub fn replace_selection(&mut self, text: &str) -> Result<EditResult, EditError> {
        self.edit(self.edit.selection.range(), text)
    }

    /// As próximas edições formam uma única unidade de desfazer.
    pub fn begin_undo_group(&mut self) {
        if !self.edit.group_open {
            let sel = self.edit.selection;
            self.push_transaction(Vec::new(), sel, sel);
            self.edit.group_open = true;
        }
    }

    pub fn end_undo_group(&mut self) {
        if self.edit.group_open {
            self.edit.group_open = false;
            if self.edit.undo.last().is_some_and(|t| t.is_empty()) {
                self.edit.undo.pop();
            }
        }
    }

    /// Desfaz a última unidade. Devolve as alterações aplicadas, ou `None`.
    pub fn undo(&mut self) -> Option<Vec<EditResult>> {
        self.end_undo_group();
        let t = self.edit.undo.pop()?;
        let mut results = Vec::with_capacity(t.changes.len());
        if let Some(b) = &t.bulk {
            results.push(self.swap_rope(b.before.clone(), b.start, b.new_end, b.old_end));
        }
        for c in t.changes.iter().rev() {
            results.push(self.apply(c.start, c.inserted.len(), &c.removed));
        }
        self.edit.selection = t.before;
        self.edit.redo.push(t);
        Some(results)
    }

    /// Refaz a última unidade desfeita.
    pub fn redo(&mut self) -> Option<Vec<EditResult>> {
        self.end_undo_group();
        let t = self.edit.redo.pop()?;
        let mut results = Vec::with_capacity(t.changes.len());
        if let Some(b) = &t.bulk {
            results.push(self.swap_rope(b.after.clone(), b.start, b.old_end, b.new_end));
        }
        for c in &t.changes {
            results.push(self.apply(c.start, c.removed.len(), &c.inserted));
        }
        self.edit.selection = t.after;
        self.edit.undo.push(t);
        Some(results)
    }

    /// Bytes de texto guardados no histórico (desfazer + refazer).
    pub fn history_bytes(&self) -> u64 {
        self.edit.history_bytes as u64
    }

    /// Unidades descartadas pelo limite do histórico.
    pub fn history_dropped(&self) -> u64 {
        self.edit.dropped
    }

    /// Ajusta o limite do histórico (0 = padrão).
    pub fn set_history_limit(&mut self, bytes: u64) {
        self.edit.history_limit = bytes as usize;
        self.enforce_history_limit();
    }

    /// Descarta as unidades mais antigas até caber no limite. A mais recente de
    /// desfazer (inclusive um grupo aberto) nunca é descartada.
    fn enforce_history_limit(&mut self) {
        let limit = if self.edit.history_limit == 0 { HISTORY_LIMIT_BYTES as usize } else { self.edit.history_limit };
        while self.edit.history_bytes > limit && self.edit.undo.len() > 1 {
            let t = self.edit.undo.remove(0);
            self.edit.history_bytes -= t.size();
            self.edit.dropped += 1;
            if !t.is_empty() {
                self.edit.base_id = t.id;
            }
        }
        while self.edit.history_bytes > limit && !self.edit.redo.is_empty() {
            let t = self.edit.redo.remove(0);
            self.edit.history_bytes -= t.size();
            self.edit.dropped += 1;
        }
    }

    fn push_transaction(&mut self, changes: Vec<Change>, before: Selection, after: Selection) {
        self.edit.next_id += 1;
        let id = self.edit.next_id;
        self.edit.undo.push(Transaction { id, changes, bulk: None, before, after });
    }

    /// Fecha o grupo de desfazer aberto com `sel` como a seleção depois dele (refazer o
    /// grupo volta a essa seleção) e a aplica (D4, indentação de bloco).
    pub(crate) fn end_undo_group_with_selection(&mut self, sel: Selection) {
        if self.edit.group_open
            && let Some(t) = self.edit.undo.last_mut()
        {
            t.after = sel;
        }
        self.edit.selection = sel;
        self.end_undo_group();
    }

    /// Registra uma troca em massa já aplicada à rope (D3) como uma unidade de desfazer.
    pub(crate) fn push_bulk(&mut self, bulk: Bulk, before: Selection, after: Selection) -> EditResult {
        self.end_undo_group();
        self.edit.revision += 1;
        let result = Self::describe(&bulk.before, &bulk.after, bulk.start, bulk.old_end, bulk.new_end, self.edit.revision);
        self.edit.history_bytes += bulk.size;
        let redo_bytes: usize = self.edit.redo.iter().map(Transaction::size).sum();
        self.edit.history_bytes -= redo_bytes;
        self.edit.redo.clear();
        self.edit.next_id += 1;
        let id = self.edit.next_id;
        self.edit.undo.push(Transaction { id, changes: Vec::new(), bulk: Some(bulk), before, after });
        self.edit.selection = after;
        self.enforce_history_limit();
        result
    }

    /// Troca a rope inteira (desfazer ou refazer uma troca em massa).
    fn swap_rope(&mut self, to: crop::Rope, start: usize, cur_end: usize, new_end: usize) -> EditResult {
        let from = std::mem::replace(&mut self.rope, to);
        self.endings.set(None); // texto trocado inteiro: recontar na próxima consulta
        self.syntax_reset(); // troca em massa: parse do zero (ADR 0004)
        self.edit.revision += 1;
        Self::describe(&from, &self.rope, start, cur_end, new_end, self.edit.revision)
    }

    /// A mudança de `old[start..old_end]` para `new[start..new_end]` como um único trecho.
    fn describe(old: &crop::Rope, new: &crop::Rope, start: usize, old_end: usize, new_end: usize, revision: u64) -> EditResult {
        let breaks = |r: &crop::Rope, a: usize, b: usize| -> u64 { r.byte_slice(a..b).chunks().map(|c| c.bytes().filter(|&x| x == b'\n').count() as u64).sum() };
        EditResult {
            revision,
            start: start as u64,
            removed_len: (old_end - start) as u64,
            inserted_len: (new_end - start) as u64,
            first_line: old.line_of_byte(start) as u64,
            removed_line_breaks: breaks(old, start, old_end),
            inserted_line_breaks: breaks(new, start, new_end),
        }
    }

    /// Única operação que muda o texto. Os limites já foram validados.
    fn apply(&mut self, start: usize, remove_len: usize, insert: &str) -> EditResult {
        let first_line = self.rope.line_of_byte(start) as u64;
        let removed_line_breaks = if remove_len == 0 {
            0
        } else {
            self.rope.byte_slice(start..start + remove_len).chunks().map(|c| c.bytes().filter(|&b| b == b'\n').count() as u64).sum()
        };
        let inserted_line_breaks = insert.bytes().filter(|&b| b == b'\n').count() as u64;
        // Contagem de terminadores: tira a do trecho antigo e soma a do novo (bloco 5).
        let old_endings = self.endings.get().map(|_| self.window_endings(start, start + remove_len));
        // Destaque (bloco 6): pontos antigos da edição, antes de trocar o texto.
        let syntax = self.syntax_edit_begin(start, start + remove_len);
        self.rope.replace(start..start + remove_len, insert);
        if let (Some(mut c), Some(old)) = (self.endings.get(), old_endings) {
            let new = self.window_endings(start, start + insert.len());
            c.lf = c.lf + new.lf - old.lf;
            c.crlf = c.crlf + new.crlf - old.crlf;
            c.lone_cr = c.lone_cr + new.lone_cr - old.lone_cr;
            self.endings.set(Some(c));
        }
        self.edit.revision += 1;
        self.syntax_edit_end(syntax, start, start + remove_len, start + insert.len());
        EditResult {
            revision: self.edit.revision,
            start: start as u64,
            removed_len: remove_len as u64,
            inserted_len: insert.len() as u64,
            first_line,
            removed_line_breaks,
            inserted_line_breaks,
        }
    }
}
