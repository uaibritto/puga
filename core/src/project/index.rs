//! Índice de caminhos do projeto (ADR 0007, parte 2, etapa E3): percurso recursivo em
//! segundo plano, só na memória, mantido pelos eventos que já chegam.
//!
//! - **Q5:** o percurso não entra em pastas excluídas, em `.git` nem em links (o nome do
//!   link entra; o destino nunca é seguido). A classificação é a da E1 e da E2: a listagem
//!   lê o `.gitignore` da pasta e consulta a sensibilidade do volume na mesma operação.
//! - **Q6:** o caminho de um evento marca a pasta indexada que contém o item (bytes); o que
//!   não cai numa pasta indexada é descartado inteiro. Perda de eventos refaz o percurso;
//!   `MustScanSubDirs`, a subárvore.
//! - **Q7:** limite provisório de [`MAX_ENTRIES`] entradas **descobertas e mantidas**:
//!   pastas, arquivos e links (decisão do fundador, 2026-11-28). Uma listagem que passaria
//!   do limite não é aplicada; o percurso para e o índice fica incompleto. O percurso não
//!   atravessa pontos de montagem: uma pasta de outro volume é uma regra, não uma falha.
//! - **Q11:** estados construindo, disponível, incompleto e indisponível, calculados aqui
//!   (a única fonte). A suspensão por leitura presa (seção 7.2) é informada pelo adaptador.
//! - **Uma operação de índice por projeto** (Q7, seção 7.1): [`ProjectIndex::next_request`]
//!   só entrega um pedido quando não há outro pendente (regra A da P8: um pedido só deixa
//!   de estar pendente quando a chamada volta).
//! - Nada é persistido; o índice é liberado ao fechar o projeto (T5).

use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::Ordering;

use super::ignore::{self, CaseSensitivity, Fold, IgnoreRules, IncompleteReason as RulesReason, ReadOutcome, RuleProblem, VolumeCases};
use super::listing::{Entry, EntryKind, ListError};
use super::quick_open::{self, Candidate, Query};
use super::{FolderId, Generation, ListRequest, ListResult, NEXT_GENERATION, ROOT, relative_components};

/// Partes em que a pontuação de uma consulta é dividida, no máximo (threads só durante a
/// consulta), e o tamanho mínimo de cada parte.
const QUERY_THREADS: usize = 4;
const QUERY_CHUNK_MIN: usize = 8192;

/// Entradas mantidas pelo índice, no máximo (provisório, ADR 0007, seção 10): pastas,
/// arquivos e links.
pub const MAX_ENTRIES: usize = 250_000;

/// Estado do índice (ADR 0007, Q11).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IndexState {
    /// Primeiro percurso, ou percurso refeito depois de perda de eventos ou de
    /// `MustScanSubDirs`. Resultados só com a marca de parciais.
    Building,
    Available,
    /// O percurso terminou com partes faltando, ou está suspenso (leitura presa).
    Incomplete,
    /// Pasta ampla, raiz perdida ou volume indisponível, projeto encerrado.
    Unavailable,
}

/// Motivos de incompleto (Q11).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IndexIncomplete {
    /// Limite de entradas (Q7).
    EntryLimit,
    /// Pastas sem permissão ou com erro de leitura.
    UnreadFolders,
    /// `.gitignore` desconsiderado por limite ou ilegível (Q1).
    RuleFile,
    /// Sensibilidade do volume desconhecida (Q3).
    UnknownCaseSensitivity,
    /// Uma leitura passou de 5 s e o percurso está suspenso (seção 7.2).
    VolumeNotResponding,
}

/// Por que o índice está indisponível.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IndexUnavailable {
    BroadRoot,
    RootUnavailable,
    Closed,
}

/// Situação do índice para a interface.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndexStatus {
    pub state: IndexState,
    pub incomplete: Vec<IndexIncomplete>,
    pub unavailable: Option<IndexUnavailable>,
    /// Entradas mantidas (pastas, arquivos e links).
    pub entries: usize,
    /// Arquivos e links (o que a abertura rápida poderá abrir).
    pub files: usize,
    /// Pastas indexadas que não puderam ser lidas.
    pub unread_folders: usize,
    /// Pastas ainda não lidas ou marcadas para reler.
    pub pending_folders: usize,
    /// Pastas de outro volume dentro do projeto (não indexadas, por regra).
    pub other_volume_folders: usize,
}

#[derive(Debug)]
struct IFolder {
    parent: Option<FolderId>,
    name: Vec<u8>,
    /// Entradas da última listagem (todas, inclusive as excluídas: a reclassificação
    /// acontece sem reler).
    entries: Option<BTreeMap<Vec<u8>, Entry>>,
    /// Quantas entradas desta pasta estão no índice, e quantas são arquivos ou links.
    kept: usize,
    kept_files: usize,
    /// Subpastas indexadas.
    children: BTreeMap<Vec<u8>, FolderId>,
    rules: Option<ReadOutcome>,
    case: Option<CaseSensitivity>,
    error: Option<ListError>,
    other_volume: bool,
    /// A listagem não foi aplicada por causa do limite de entradas.
    over_limit: bool,
    dirty: bool,
    requested_seq: u64,
    applied_seq: u64,
    returned_seq: u64,
}

impl IFolder {
    fn new(parent: Option<FolderId>, name: Vec<u8>) -> IFolder {
        IFolder {
            parent,
            name,
            entries: None,
            kept: 0,
            kept_files: 0,
            children: BTreeMap::new(),
            rules: None,
            case: None,
            error: None,
            other_volume: false,
            over_limit: false,
            dirty: true,
            requested_seq: 0,
            applied_seq: 0,
            returned_seq: 0,
        }
    }
    fn in_flight(&self) -> bool {
        self.requested_seq > self.applied_seq.max(self.returned_seq)
    }
}

/// O índice de um projeto.
pub struct ProjectIndex {
    generation: Generation,
    broad: bool,
    closed: bool,
    limit: usize,
    folders: HashMap<FolderId, IFolder>,
    next_id: u32,
    rules: IgnoreRules,
    rules_stale: bool,
    cases: VolumeCases,
    /// Dispositivo da raiz: o percurso não atravessa pontos de montagem.
    root_device: Option<i32>,
    root_unavailable: bool,
    /// Percurso refeito (perda, `MustScanSubDirs`, "Tentar de novo"): construindo até
    /// não haver nada pendente.
    rewalk: bool,
    limit_reached: bool,
    suspended: bool,
    kept_total: usize,
    files_total: usize,
    /// Versão do conteúdo: muda a cada listagem aplicada (a tabela da consulta é refeita).
    version: u64,
    /// Tabela da consulta (E4): caminhos de arquivos e links, com o texto derivado, refeita
    /// quando o conteúdo muda. Só na memória.
    table: Option<QueryTable>,
}

/// Arquivos e links do índice, prontos para a consulta.
struct QueryTable {
    version: u64,
    paths: Vec<Vec<u8>>,
    texts: Vec<String>,
    name_starts: Vec<usize>,
    /// Máscara das letras e algarismos de cada caminho e se ele é ASCII (caminho rápido).
    masks: Vec<u64>,
    ascii: Vec<bool>,
}

/// Resultado de uma consulta (ADR 0007, Q8).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QueryResult {
    /// Total de arquivos e links que casam (os mostrados são no máximo `limit`).
    pub total: usize,
    /// Caminhos relativos à raiz, em bytes, na ordem de exibição.
    pub paths: Vec<Vec<u8>>,
    /// A consulta foi abandonada porque uma mais nova chegou.
    pub cancelled: bool,
}

impl ProjectIndex {
    /// Índice novo de um projeto. Numa pasta ampla, nunca percorre (D7): fica
    /// indisponível.
    pub fn new(broad: bool) -> ProjectIndex {
        ProjectIndex::with_limit(broad, MAX_ENTRIES)
    }

    /// Com outro limite de entradas (testes).
    pub fn with_limit(broad: bool, limit: usize) -> ProjectIndex {
        let mut folders = HashMap::new();
        folders.insert(ROOT, IFolder::new(None, Vec::new()));
        ProjectIndex {
            generation: Generation(NEXT_GENERATION.fetch_add(1, Ordering::Relaxed)),
            broad,
            closed: false,
            limit,
            folders,
            next_id: 1,
            rules: IgnoreRules::new(),
            rules_stale: false,
            cases: VolumeCases::new(),
            root_device: None,
            root_unavailable: false,
            rewalk: false,
            limit_reached: false,
            suspended: false,
            kept_total: 0,
            files_total: 0,
            version: 0,
            table: None,
        }
    }

    pub fn generation(&self) -> Generation {
        self.generation
    }

    /// Próximo pedido de listagem, das pastas mais rasas para as mais fundas. No máximo
    /// um pendente por vez (uma operação de índice por projeto); nenhum numa pasta ampla,
    /// com o projeto encerrado ou com a raiz indisponível. Depois do limite, só as pastas
    /// já listadas são relidas.
    pub fn next_request(&mut self) -> Option<ListRequest> {
        if self.broad || self.closed || self.root_unavailable || self.folders.values().any(IFolder::in_flight) {
            return None;
        }
        let limit_reached = self.limit_reached;
        let id = self
            .folders
            .iter()
            .filter(|(_, f)| f.dirty && !f.other_volume && !(limit_reached && f.entries.is_none()))
            .map(|(id, _)| (self.depth(*id), *id))
            .min()?
            .1;
        let components = self.components(id);
        let f = self.folders.get_mut(&id).expect("conhecida");
        f.dirty = false;
        f.requested_seq += 1;
        Some(ListRequest { generation: self.generation, folder: id, seq: f.requested_seq, components, read_rules: true })
    }

    /// Há um pedido pendente (a chamada ainda não voltou).
    pub fn in_flight(&self) -> bool {
        self.folders.values().any(IFolder::in_flight)
    }

    /// Aplica o resultado de uma listagem. Resultados que não valem mais (geração
    /// encerrada, pasta fora do índice, pedido antigo) são descartados. Devolve se foi
    /// aplicado.
    pub fn apply(&mut self, r: ListResult) -> bool {
        let usable = !self.closed && r.generation == self.generation && self.folders.get(&r.folder).is_some_and(|f| r.seq > f.applied_seq && r.seq <= f.requested_seq);
        if !usable {
            if let Some(f) = self.folders.get_mut(&r.folder)
                && r.generation == self.generation
                && r.seq <= f.requested_seq
            {
                f.returned_seq = f.returned_seq.max(r.seq);
            }
            return false;
        }
        let id = r.folder;
        self.version += 1;
        {
            let f = self.folders.get_mut(&id).expect("usável");
            f.applied_seq = r.seq;
            f.returned_seq = f.returned_seq.max(r.seq);
        }
        match r.outcome {
            Err(e) => {
                if id == ROOT && matches!(e, ListError::VolumeUnavailable | ListError::NotFound) {
                    self.root_unavailable = true;
                }
                let parent = self.folders[&id].parent;
                if e == ListError::NotFound
                    && let Some(p) = parent
                {
                    // Apagada ou movida: a pasta pai decide.
                    self.mark(p);
                }
                let f = self.folders.get_mut(&id).expect("usável");
                f.error = Some(e);
            }
            Ok(list) => {
                if id == ROOT {
                    self.root_unavailable = false;
                    if self.root_device.is_none() {
                        self.root_device = r.volume.map(|(dev, _)| dev);
                    }
                }
                if let Some((dev, case)) = r.volume {
                    self.cases.record(dev, case);
                    if id != ROOT && self.root_device.is_some_and(|root| root != dev) {
                        // Outro volume: regra do índice, não falha (Q7).
                        self.drop_children(id);
                        self.set_kept(id, 0, 0);
                        let f = self.folders.get_mut(&id).expect("usável");
                        f.other_volume = true;
                        f.entries = None;
                        f.error = None;
                        return true;
                    }
                }
                let new: BTreeMap<Vec<u8>, Entry> = list.into_iter().map(|e| (e.name.clone(), e)).collect();
                let f = self.folders.get_mut(&id).expect("usável");
                f.error = None;
                f.other_volume = false;
                if let Some((_, case)) = r.volume {
                    f.case = Some(case);
                }
                let old_entries = f.entries.replace(new);
                if f.rules != r.rules {
                    f.rules = r.rules;
                    self.rules_stale = true;
                }
                if self.rules_stale {
                    self.rebuild_rules();
                    // As regras desta pasta valem para ela e para tudo abaixo.
                    self.reclassify_subtree(id);
                } else {
                    self.reclassify(id);
                }
                // Limite (Q7): a listagem que passaria do limite não é aplicada.
                if self.kept_total > self.limit {
                    self.drop_children(id);
                    self.set_kept(id, 0, 0);
                    let f = self.folders.get_mut(&id).expect("usável");
                    f.entries = old_entries.filter(|_| false);
                    f.over_limit = true;
                    self.limit_reached = true;
                    return true;
                }
            }
        }
        if self.rewalk && !self.anything_pending() {
            self.rewalk = false;
        }
        true
    }

    /// O pedido voltou sem resultado aplicável (raiz ainda não conferida): deixa de estar
    /// pendente (regra A) e a pasta continua marcada.
    pub fn returned_unanswered(&mut self, generation: Generation, id: FolderId, seq: u64) {
        if self.closed || generation != self.generation {
            return;
        }
        if let Some(f) = self.folders.get_mut(&id)
            && seq <= f.requested_seq
        {
            f.returned_seq = f.returned_seq.max(seq);
            f.dirty = true;
        }
    }

    /// Caminho de evento (Q6), comparado em bytes: só a pasta indexada que contém o item
    /// (e o próprio item, se for uma pasta indexada) é marcada. Devolve se algo foi marcado;
    /// o resto é descartado sem rastro.
    pub fn mark_dirty_path(&mut self, root_path: &[u8], event_path: &[u8]) -> bool {
        if self.closed || self.broad {
            return false;
        }
        let Some(rel) = relative_components(root_path, event_path) else { return false };
        if rel.is_empty() {
            return self.mark(ROOT);
        }
        let mut marked = false;
        if let Some(parent) = self.walk(&rel[..rel.len() - 1]) {
            marked |= self.mark(parent);
        }
        if let Some(own) = self.walk(&rel) {
            marked |= self.mark(own);
        }
        marked
    }

    /// `MustScanSubDirs`: relê a subárvore indexada a partir da pasta indexada mais funda
    /// do caminho; construindo até terminar.
    pub fn must_scan_subdirs(&mut self, root_path: &[u8], event_path: &[u8]) -> bool {
        if self.closed || self.broad {
            return false;
        }
        let Some(rel) = relative_components(root_path, event_path) else { return false };
        let mut deepest = ROOT;
        for name in &rel {
            match self.folders[&deepest].children.get(name) {
                Some(&next) => deepest = next,
                None => break,
            }
        }
        for id in self.subtree(deepest) {
            self.mark(id);
        }
        self.rewalk = true;
        true
    }

    /// Perda de eventos (ou `RootChanged`): refaz o percurso inteiro. Até terminar, o
    /// índice está construindo, e o conteúdo anterior nunca é apresentado como atual.
    pub fn signal_loss(&mut self) {
        if self.closed || self.broad {
            return;
        }
        for f in self.folders.values_mut() {
            f.dirty = true;
        }
        self.rewalk = true;
    }

    /// Raiz perdida ou volume fora (informado pela conferência da raiz): indisponível. Ao
    /// voltar, o percurso é refeito.
    pub fn set_root_unavailable(&mut self, unavailable: bool) {
        if self.root_unavailable && !unavailable {
            self.signal_loss();
        }
        self.root_unavailable = unavailable;
    }

    /// Suspensão por leitura presa (seção 7.2), informada pelo adaptador.
    pub fn set_suspended(&mut self, suspended: bool) {
        self.suspended = suspended;
    }

    /// "Tentar de novo" (Q11): relê as pastas com erro e, se o limite foi atingido, refaz o
    /// percurso.
    pub fn retry(&mut self) {
        if self.closed || self.broad {
            return;
        }
        if self.limit_reached {
            self.limit_reached = false;
            for f in self.folders.values_mut() {
                f.over_limit = false;
                f.dirty = true;
            }
            self.rewalk = true;
            return;
        }
        for f in self.folders.values_mut() {
            if f.error.is_some() {
                f.dirty = true;
            }
        }
    }

    /// Encerra (T5): resultados atrasados são descartados; o índice é liberado.
    pub fn close(&mut self) {
        self.closed = true;
        self.table = None;
        self.folders.clear();
        self.kept_total = 0;
        self.files_total = 0;
    }

    pub fn status(&self) -> IndexStatus {
        let unread = self.folders.values().filter(|f| f.error.is_some()).count();
        let pending = self.folders.values().filter(|f| f.dirty || f.in_flight()).count();
        let other = self.folders.values().filter(|f| f.other_volume).count();
        let mut s = IndexStatus {
            state: IndexState::Available,
            incomplete: Vec::new(),
            unavailable: None,
            entries: self.kept_total,
            files: self.files_total,
            unread_folders: unread,
            pending_folders: pending,
            other_volume_folders: other,
        };
        let unavailable = if self.closed {
            Some(IndexUnavailable::Closed)
        } else if self.broad {
            Some(IndexUnavailable::BroadRoot)
        } else if self.root_unavailable {
            Some(IndexUnavailable::RootUnavailable)
        } else {
            None
        };
        if let Some(u) = unavailable {
            s.state = IndexState::Unavailable;
            s.unavailable = Some(u);
            return s;
        }
        if self.limit_reached {
            s.incomplete.push(IndexIncomplete::EntryLimit);
        }
        if unread > 0 {
            s.incomplete.push(IndexIncomplete::UnreadFolders);
        }
        if self.rules.problems().next().is_some() {
            s.incomplete.push(IndexIncomplete::RuleFile);
        }
        if self.cases.incomplete_reasons().contains(&RulesReason::UnknownCaseSensitivity) {
            s.incomplete.push(IndexIncomplete::UnknownCaseSensitivity);
        }
        if self.suspended {
            s.incomplete.insert(0, IndexIncomplete::VolumeNotResponding);
            s.state = IndexState::Incomplete;
            return s;
        }
        let never_listed = self.folders.values().any(|f| f.entries.is_none() && f.error.is_none() && !f.other_volume && !f.over_limit && !(self.limit_reached && f.requested_seq == 0));
        if never_listed || (self.rewalk && pending > 0) {
            s.state = IndexState::Building;
        } else if !s.incomplete.is_empty() {
            s.state = IndexState::Incomplete;
        }
        s
    }

    /// Entradas mantidas (caminho relativo à raiz em bytes e tipo). Para testes e para a
    /// consulta da E4.
    pub fn entries(&self) -> Vec<(Vec<u8>, EntryKind)> {
        let mut out = Vec::with_capacity(self.kept_total);
        let mut stack = vec![(ROOT, Vec::<u8>::new())];
        while let Some((id, prefix)) = stack.pop() {
            let Some(f) = self.folders.get(&id) else { continue };
            let Some(entries) = f.entries.as_ref() else { continue };
            let mut dir = self.components(id);
            let fold = self.fold(id);
            for e in entries.values() {
                let mut path = prefix.clone();
                if !path.is_empty() {
                    path.push(b'/');
                }
                path.extend_from_slice(&e.name);
                let kept = match e.kind {
                    EntryKind::Directory => f.children.contains_key(&e.name),
                    _ => self.keeps(&mut dir, fold, &e.name, e.kind),
                };
                if !kept {
                    continue;
                }
                if let Some(&c) = f.children.get(&e.name) {
                    stack.push((c, path.clone()));
                }
                out.push((path, e.kind));
            }
        }
        out.sort();
        out
    }

    /// Consulta por nome (ADR 0007, Q8): arquivos e links (pastas ficam fora dos
    /// resultados), os `limit` melhores na ordem de exibição, e o total. `cancelled` é
    /// consultado de tempos em tempos: uma consulta mais nova abandona esta. Sem consulta,
    /// ou num índice indisponível, nada.
    pub fn query(&mut self, forms: &[&[u8]], limit: usize, cancelled: &(dyn Fn() -> bool + Sync)) -> QueryResult {
        let empty = QueryResult { total: 0, paths: Vec::new(), cancelled: false };
        if Query::new(forms).is_empty() || self.closed || self.broad || self.root_unavailable {
            return empty;
        }
        if self.table.as_ref().is_none_or(|t| t.version != self.version) {
            self.table = Some(self.build_table());
        }
        let t = self.table.as_ref().expect("feita");
        // A pontuação é dividida em até `QUERY_THREADS` partes, só durante a consulta (fora
        // da thread principal; nenhuma chamada ao sistema de arquivos). Cada parte confere o
        // cancelamento.
        let n = t.paths.len();
        let parts = QUERY_THREADS.min(n.div_ceil(QUERY_CHUNK_MIN)).max(1);
        let chunk = n.div_ceil(parts);
        let score_range = |lo: usize, hi: usize| -> Option<Vec<(i64, usize)>> {
            let q = Query::new(forms);
            let mut out = Vec::new();
            for i in lo..hi {
                if (i - lo).is_multiple_of(2048) && cancelled() {
                    return None;
                }
                if let Some(s) = q.score_table(&Candidate { text: &t.texts[i], name_start: t.name_starts[i] }, t.masks[i], t.ascii[i]) {
                    out.push((s, i));
                }
            }
            Some(out)
        };
        let results: Vec<Option<Vec<(i64, usize)>>> = if parts == 1 {
            vec![score_range(0, n)]
        } else {
            std::thread::scope(|scope| {
                let handles: Vec<_> = (0..parts).map(|k| {
                    let (lo, hi) = (k * chunk, ((k + 1) * chunk).min(n));
                    let f = &score_range;
                    scope.spawn(move || f(lo, hi))
                }).collect();
                handles.into_iter().map(|h| h.join().unwrap_or(None)).collect()
            })
        };
        let mut scored: Vec<(i64, usize)> = Vec::new();
        for r in results {
            match r {
                Some(v) => scored.extend(v),
                None => return QueryResult { cancelled: true, ..empty },
            }
        }
        let refs: Vec<&[u8]> = t.paths.iter().map(Vec::as_slice).collect();
        let (total, best) = quick_open::top(scored, &refs, limit);
        QueryResult { total, paths: best.into_iter().map(|(_, i)| t.paths[i].clone()).collect(), cancelled: false }
    }

    fn build_table(&self) -> QueryTable {
        let mut paths = Vec::with_capacity(self.files_total);
        let mut texts = Vec::with_capacity(self.files_total);
        let mut name_starts = Vec::with_capacity(self.files_total);
        let mut masks = Vec::with_capacity(self.files_total);
        let mut ascii = Vec::with_capacity(self.files_total);
        for (path, kind) in self.entries() {
            if kind == EntryKind::Directory {
                continue;
            }
            let text = String::from_utf8_lossy(&path).into_owned();
            let ns = quick_open::char_boundary(&text, text.rfind('/').map_or(0, |i| i + 1));
            masks.push(quick_open::ascii_mask(text.as_bytes()));
            ascii.push(text.is_ascii());
            paths.push(path);
            texts.push(text);
            name_starts.push(ns);
        }
        QueryTable { version: self.version, paths, texts, name_starts, masks, ascii }
    }

    /// Bytes aproximados que o índice ocupa (nomes, entradas e pastas), para a medição da
    /// E3.
    pub fn approximate_bytes(&self) -> usize {
        let entry = std::mem::size_of::<Entry>() + 3 * std::mem::size_of::<usize>();
        let folder = std::mem::size_of::<IFolder>() + 4 * std::mem::size_of::<usize>();
        let tree: usize = self.folders.values().map(|f| folder + f.name.len() + f.entries.as_ref().map_or(0, |e| e.values().map(|x| entry + 2 * x.name.len()).sum::<usize>())).sum();
        let table = self.table.as_ref().map_or(0, |t| t.paths.iter().zip(&t.texts).map(|(p, s)| p.len() + s.len() + 2 * std::mem::size_of::<Vec<u8>>() + std::mem::size_of::<usize>()).sum());
        tree + table
    }

    // --- interno -------------------------------------------------------------------

    fn mark(&mut self, id: FolderId) -> bool {
        match self.folders.get_mut(&id) {
            Some(f) if !self.closed => {
                f.dirty = true;
                true
            }
            _ => false,
        }
    }

    fn anything_pending(&self) -> bool {
        self.folders.values().any(|f| f.dirty || f.in_flight())
    }

    fn walk(&self, components: &[Vec<u8>]) -> Option<FolderId> {
        let mut cur = ROOT;
        for name in components {
            cur = *self.folders.get(&cur)?.children.get(name)?;
        }
        Some(cur)
    }

    fn components(&self, id: FolderId) -> Vec<Vec<u8>> {
        let mut out = Vec::new();
        let mut cur = &self.folders[&id];
        while let Some(p) = cur.parent {
            out.push(cur.name.clone());
            cur = &self.folders[&p];
        }
        out.reverse();
        out
    }

    fn depth(&self, id: FolderId) -> usize {
        let mut d = 0;
        let mut cur = id;
        while let Some(p) = self.folders.get(&cur).and_then(|f| f.parent) {
            d += 1;
            cur = p;
        }
        d
    }

    fn subtree(&self, id: FolderId) -> Vec<FolderId> {
        let mut out = vec![id];
        let mut i = 0;
        while i < out.len() {
            if let Some(f) = self.folders.get(&out[i]) {
                out.extend(f.children.values().copied());
            }
            i += 1;
        }
        out
    }

    fn fold(&self, id: FolderId) -> Fold {
        self.folders.get(&id).and_then(|f| f.case).map_or(Fold::Insensitive, CaseSensitivity::fold)
    }

    /// A entrada `name` da pasta (caminho `dir`, sensibilidade `fold`) fica no índice
    /// (Q5). `dir` volta como estava.
    fn keeps(&self, dir: &mut Vec<Vec<u8>>, fold: Fold, name: &[u8], kind: EntryKind) -> bool {
        if ignore::is_hidden_by_puga(name) {
            return false;
        }
        dir.push(name.to_vec());
        let kept = self.rules.classify(dir, kind, fold).is_indexed();
        dir.pop();
        kept
    }

    fn set_kept(&mut self, id: FolderId, kept: usize, files: usize) {
        let f = self.folders.get_mut(&id).expect("conhecida");
        self.kept_total = self.kept_total - f.kept + kept;
        self.files_total = self.files_total - f.kept_files + files;
        f.kept = kept;
        f.kept_files = files;
    }

    /// Recalcula o que a pasta mantém, a partir das entradas guardadas (sem reler):
    /// subpastas que saíram são descartadas com a subárvore; as que entraram passam a
    /// esperar a primeira listagem.
    fn reclassify(&mut self, id: FolderId) {
        let Some(entries) = self.folders[&id].entries.as_ref() else { return };
        let list: Vec<(Vec<u8>, EntryKind)> = entries.values().map(|e| (e.name.clone(), e.kind)).collect();
        let mut kept = 0;
        let mut files = 0;
        let mut dirs: Vec<Vec<u8>> = Vec::new();
        let mut dir = self.components(id);
        let fold = self.fold(id);
        for (name, kind) in &list {
            if !self.keeps(&mut dir, fold, name, *kind) {
                continue;
            }
            kept += 1;
            if *kind == EntryKind::Directory {
                dirs.push(name.clone());
            } else {
                files += 1;
            }
        }
        self.set_kept(id, kept, files);
        let old: Vec<(Vec<u8>, FolderId)> = self.folders[&id].children.iter().map(|(k, v)| (k.clone(), *v)).collect();
        for (name, child) in old {
            if !dirs.contains(&name) {
                self.drop_subtree(child);
            }
        }
        for name in dirs {
            if !self.folders[&id].children.contains_key(&name) {
                let c = FolderId(self.next_id);
                self.next_id += 1;
                self.folders.insert(c, IFolder::new(Some(id), name.clone()));
                self.folders.get_mut(&id).expect("conhecida").children.insert(name, c);
            }
        }
    }

    /// Reclassifica a pasta e tudo o que está abaixo dela (as regras dela mudaram).
    fn reclassify_subtree(&mut self, id: FolderId) {
        let mut queue = vec![id];
        while let Some(cur) = queue.pop() {
            if !self.folders.contains_key(&cur) {
                continue;
            }
            self.reclassify(cur);
            queue.extend(self.folders[&cur].children.values().copied());
        }
    }

    fn drop_children(&mut self, id: FolderId) {
        let kids: Vec<FolderId> = self.folders[&id].children.values().copied().collect();
        for c in kids {
            self.drop_subtree(c);
        }
    }

    fn drop_subtree(&mut self, id: FolderId) {
        let ids = self.subtree(id);
        if let Some(parent) = self.folders.get(&id).and_then(|f| f.parent) {
            let name = self.folders[&id].name.clone();
            if let Some(p) = self.folders.get_mut(&parent) {
                p.children.remove(&name);
            }
        }
        for d in ids {
            if let Some(f) = self.folders.remove(&d) {
                self.kept_total -= f.kept;
                self.files_total -= f.kept_files;
                if f.rules.is_some() {
                    self.rules_stale = true;
                }
            }
        }
    }

    fn rebuild_rules(&mut self) {
        let mut rules = IgnoreRules::new();
        let ids: Vec<FolderId> = self.folders.iter().filter(|(_, f)| f.rules.is_some()).map(|(id, _)| *id).collect();
        for id in ids {
            let c = self.components(id);
            if let Some(outcome) = self.folders[&id].rules.clone() {
                rules.set(&c, outcome);
            }
        }
        self.rules = rules;
        self.rules_stale = false;
    }

    /// Problemas das regras (para os motivos de incompleto).
    pub fn rule_problems(&self) -> Vec<(Vec<Vec<u8>>, RuleProblem)> {
        self.rules.problems().map(|(k, p)| (k.to_vec(), p)).collect()
    }
}
