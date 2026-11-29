//! Projeto: modelo da árvore no núcleo (ADR 0006, parte 1 do workspace; etapa P1).
//!
//! - **D2:** o modelo é do núcleo. A ordem de exibição é do Swift (T2); aqui os nomes são
//!   bytes e não têm ordem de exibição.
//! - **T4:** avisos nunca são fatos. Eles só marcam pastas a reler; a listagem decide. A
//!   comparação é por nome (bytes), tipo e identificador: nome novo é criação, nome que
//!   sumiu é remoção, mesmo identificador em outro nome é renomeação (ou movimentação
//!   entre pastas conhecidas), mesmo nome com identificador novo é substituição.
//! - **§5.2:** um caminho de evento é comparado em bytes com as pastas conhecidas (a que
//!   contém o item, depois o próprio caminho). O que não é conhecido é descartado sem
//!   deixar rastro.
//! - **T5:** cada projeto tem uma geração única. Resultados de projeto encerrado, de pasta
//!   que saiu do modelo ou mais antigos que o último aplicado são descartados.
//! - **D7, C5.1, C5.2:** numa pasta ampla, recolher descarta a pasta e todos os
//!   descendentes do modelo (expandir de novo exige nova leitura), e cada pasta
//!   expandida precisa de um observador do orçamento (seção 6.2). Num projeto comum, as
//!   pastas já listadas continuam no modelo enquanto o projeto estiver aberto.
//!
//! A fronteira (P2), o app (P3) e os adaptadores de observação (P4) não fazem parte
//! desta etapa: os avisos chegam por [`Project::mark_dirty`], [`Project::mark_dirty_path`],
//! [`Project::signal_loss`] e [`Project::must_scan_subdirs`].

pub mod broad;
pub mod budget;
pub mod ignore;
pub mod index;
pub mod listing;
mod os;
pub mod quick_open;
pub mod root;

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use budget::DescriptorBudget;
use ignore::{CaseSensitivity, Fold, IgnoreRules, ReadOutcome, RuleMatch, RuleRef, VolumeCases};
use listing::{Entry, EntryKind, ListError};

/// Pasta do modelo. A raiz da parte 1 (uma raiz por projeto) é sempre [`ROOT`]; o modelo
/// guarda a lista de raízes ([`Project::roots`]) para as partes seguintes (ADR 0006, seção 2,
/// item 2).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct FolderId(u32);

pub const ROOT: FolderId = FolderId(0);

impl FolderId {
    /// Valor para a fronteira (P2). Um valor qualquer só vale se a pasta existir no
    /// modelo: os métodos conferem e devolvem `UnknownFolder`.
    pub fn from_raw(raw: u32) -> FolderId {
        FolderId(raw)
    }
    pub fn raw(self) -> u32 {
        self.0
    }
}

/// Geração do projeto: nunca se repete no processo (T5).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Generation(u64);

static NEXT_GENERATION: AtomicU64 = AtomicU64::new(1);

impl Generation {
    /// Valor para a fronteira (P2). Uma geração forjada só faz o resultado ser
    /// descartado: `apply` confere a geração do projeto.
    pub fn from_raw(raw: u64) -> Generation {
        Generation(raw)
    }
    pub fn raw(self) -> u64 {
        self.0
    }
}

/// Como a pasta está sendo observada.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Observation {
    /// Projeto comum: o fluxo FSEvents da raiz cobre a pasta.
    ByStream,
    /// Pasta ampla com um observador do orçamento.
    Observed,
    /// Pasta ampla sem observador (orçamento esgotado): "possivelmente desatualizada"
    /// até uma releitura terminar com a pasta observada (seção 6.2).
    NotObserved,
}

/// Pedido de listagem para o executor (thread de fundo).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ListRequest {
    pub generation: Generation,
    pub folder: FolderId,
    pub seq: u64,
    /// Nomes a partir da raiz (vazio: a própria raiz).
    pub components: Vec<Vec<u8>>,
    /// Ler o `.gitignore` da pasta (ADR 0007, Q5: nunca dentro de pasta excluída nem de
    /// `.git`).
    pub read_rules: bool,
}

/// Resultado de uma listagem, devolvido ao modelo.
#[derive(Clone, Debug)]
pub struct ListResult {
    pub generation: Generation,
    pub folder: FolderId,
    pub seq: u64,
    pub outcome: Result<Vec<Entry>, ListError>,
    /// `.gitignore` lido na mesma operação (`None`: não lido, pasta excluída).
    pub rules: Option<ReadOutcome>,
    /// Volume da pasta (dispositivo) e a sensibilidade a maiúsculas dele (ADR 0007, Q3).
    pub volume: Option<(i32, CaseSensitivity)>,
}

impl ListResult {
    /// Resultado sem regras nem volume (erros e testes).
    pub fn new(generation: Generation, folder: FolderId, seq: u64, outcome: Result<Vec<Entry>, ListError>) -> ListResult {
        ListResult { generation, folder, seq, outcome, rules: None, volume: None }
    }
}

impl ListRequest {
    /// Executa o pedido a partir do descritor conferido da raiz. Na mesma operação (ADR
    /// 0007, Q1), lê o `.gitignore` da pasta, se houver e se o pedido permitir, e consulta
    /// a sensibilidade a maiúsculas do volume.
    pub fn run(&self, root: &std::os::fd::OwnedFd) -> ListResult {
        let read_rules = self.read_rules;
        let listed = listing::list_with(root, &self.components, |dir, entries| {
            let rules = read_rules.then(|| match entries.iter().find(|e| e.name == ignore::RULE_FILE) {
                None => ReadOutcome::Absent,
                Some(e) if e.kind == EntryKind::File => ignore::read_rule_file(dir),
                Some(_) => ReadOutcome::NotRegular,
            });
            let volume = os::device_id(dir).ok().map(|dev| (dev, ignore::case_sensitivity(dir)));
            (rules, volume)
        });
        match listed {
            Ok((entries, (rules, volume))) => ListResult { generation: self.generation, folder: self.folder, seq: self.seq, outcome: Ok(entries), rules, volume },
            Err(e) => ListResult::new(self.generation, self.folder, self.seq, Err(e)),
        }
    }
}

/// Classificação de uma entrada no explorador (ADR 0007, Q5).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum EntryExclusion {
    /// Sem marca; indexável.
    None,
    /// Incluída por uma negação: sem marca; indexável.
    Included,
    /// Excluída por regra: esmaecida; fora do índice.
    Excluded,
    /// Dentro de uma pasta excluída: esmaecida; fora do índice.
    ExcludedInherited,
    /// Ocultada pelo Puga (`.git`, `.DS_Store`, pelo próprio nome; D4).
    HiddenByPuga,
}

impl EntryExclusion {
    pub fn is_excluded(self) -> bool {
        matches!(self, EntryExclusion::Excluded | EntryExclusion::ExcludedInherited)
    }
}

/// Classificação e a regra que a decidiu (para a dica e o VoiceOver).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EntryClass {
    pub exclusion: EntryExclusion,
    pub rule: Option<Arc<RuleRef>>,
}

impl EntryClass {
    const NONE: EntryClass = EntryClass { exclusion: EntryExclusion::None, rule: None };
}

/// Mudanças numa pasta depois de uma releitura (nomes em bytes).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FolderChanges {
    pub folder: Option<FolderId>,
    pub first_listing: bool,
    pub created: Vec<Vec<u8>>,
    pub removed: Vec<Vec<u8>>,
    pub renamed: Vec<(Vec<u8>, Vec<u8>)>,
    pub replaced: Vec<Vec<u8>>,
}

/// Mudanças de um lote de resultados.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Changes {
    pub folders: Vec<FolderChanges>,
    /// Pasta conhecida que mudou de pasta pai (mesmo identificador): o nó, com a
    /// expansão dele, acompanha.
    pub moved: Vec<FolderId>,
    /// Pastas que saíram do modelo (removidas, substituídas ou com erro na pai).
    pub dropped: Vec<FolderId>,
    /// Pastas listadas em que a classificação de alguma entrada mudou (regras de exclusão
    /// alteradas, ADR 0007, Q5).
    pub reclassified: Vec<FolderId>,
    pub errors: Vec<(FolderId, ListError)>,
    /// Resultados descartados (geração encerrada, pasta fora do modelo ou resultado
    /// mais antigo que o aplicado).
    pub discarded: usize,
}

/// Uso indevido do modelo.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ModelError {
    Closed,
    UnknownFolder,
    /// A pasta pai ainda não foi listada, ou não tem esse nome.
    NoSuchEntry,
    /// Só pastas se expandem: arquivo, link (nunca seguido) ou outro tipo.
    NotExpandable,
    /// A raiz não se recolhe nem sai do modelo.
    Root,
}

#[derive(Debug)]
struct Folder {
    parent: Option<FolderId>,
    name: Vec<u8>,
    file_id: u64,
    entries: Option<BTreeMap<Vec<u8>, Entry>>,
    error: Option<ListError>,
    expanded: bool,
    children: BTreeMap<Vec<u8>, FolderId>,
    dirty: bool,
    requested_seq: u64,
    applied_seq: u64,
    /// Maior número de pedido já devolvido (aplicado ou guardado): a listagem pendente é a
    /// de `requested_seq` enquanto este for menor (regra A).
    returned_seq: u64,
    /// Pedidos até este número foram feitos por um caminho que não vale mais: o resultado
    /// é descartado quando voltar, mas conta como pendente até lá (regra A).
    stale_seq: u64,
    observation: Observation,
    refresh: bool,
    /// `.gitignore` da última listagem (`None`: não lido).
    rules: Option<ReadOutcome>,
    /// Sensibilidade a maiúsculas do volume da pasta (ADR 0007, Q3).
    case: Option<CaseSensitivity>,
    /// Classificação das entradas, na ordem de `entries`.
    classes: Vec<EntryClass>,
    /// Pasta ampla: o `.gitignore` tem um observador próprio do orçamento (ADR 0007, E2:
    /// gravações no mesmo arquivo não mudam a pasta e o kqueue da pasta não as vê).
    rule_watch: bool,
}

impl Folder {
    fn new(parent: Option<FolderId>, name: Vec<u8>, file_id: u64, observation: Observation) -> Folder {
        Folder {
            parent,
            name,
            file_id,
            entries: None,
            error: None,
            expanded: true,
            children: BTreeMap::new(),
            dirty: true,
            requested_seq: 0,
            applied_seq: 0,
            returned_seq: 0,
            stale_seq: 0,
            observation,
            refresh: false,
            rules: None,
            case: None,
            classes: Vec::new(),
            rule_watch: false,
        }
    }
    /// Identificador do `.gitignore` regular listado na pasta.
    fn rule_file_id(&self) -> Option<u64> {
        let e = self.entries.as_ref()?.get(ignore::RULE_FILE)?;
        (e.kind == EntryKind::File).then_some(e.file_id)
    }
    fn in_flight(&self) -> bool {
        self.requested_seq > self.applied_seq.max(self.returned_seq)
    }
}

/// Modelo de um projeto aberto.
pub struct Project {
    generation: Generation,
    broad: bool,
    closed: bool,
    folders: HashMap<FolderId, Folder>,
    next_id: u32,
    loss_pending: bool,
    /// Raízes do projeto (ADR 0006, seção 2, item 2: o modelo guarda uma lista). Na parte 1,
    /// sempre uma só: [`ROOT`].
    roots: Vec<FolderId>,
    /// Pastas conhecidas que sumiram da pasta pai sem destino conhecido ainda: (nó, pai
    /// antiga, nome antigo, identificador). Ficam até aparecerem em outra pasta ou até
    /// não haver mais releitura pendente (P8).
    orphans: Vec<(FolderId, FolderId, Vec<u8>, u64)>,
    /// Regras de exclusão do projeto (ADR 0007), refeitas a partir dos `.gitignore` das
    /// pastas listadas quando mudam ou quando o caminho de uma pasta com regras muda.
    rules: IgnoreRules,
    rules_stale: bool,
    /// Sensibilidade a maiúsculas por volume (ADR 0007, Q3).
    cases: VolumeCases,
}

impl Project {
    /// Projeto novo com a raiz expandida e marcada para a primeira listagem. Numa pasta
    /// ampla, a raiz também precisa de um observador do orçamento.
    pub fn new(broad: bool, budget: &mut DescriptorBudget) -> Project {
        let observation = observation_for(broad, budget);
        let mut folders = HashMap::new();
        folders.insert(ROOT, Folder::new(None, Vec::new(), 0, observation));
        Project {
            generation: Generation(NEXT_GENERATION.fetch_add(1, Ordering::Relaxed)),
            broad,
            closed: false,
            folders,
            next_id: 1,
            loss_pending: false,
            roots: vec![ROOT],
            orphans: Vec::new(),
            rules: IgnoreRules::new(),
            rules_stale: false,
            cases: VolumeCases::new(),
        }
    }

    /// Raízes do projeto, na ordem em que foram acrescentadas (parte 1: só [`ROOT`]).
    pub fn roots(&self) -> &[FolderId] {
        &self.roots
    }

    /// A raiz a que os caminhos de evento se referem (parte 1: a única).
    fn primary_root(&self) -> FolderId {
        self.roots[0]
    }

    pub fn generation(&self) -> Generation {
        self.generation
    }
    pub fn is_broad(&self) -> bool {
        self.broad
    }
    pub fn is_closed(&self) -> bool {
        self.closed
    }
    /// Pastas no modelo (a raiz inclusive).
    pub fn folder_count(&self) -> usize {
        self.folders.len()
    }
    /// Subpasta conhecida pelo nome (bytes).
    pub fn child(&self, parent: FolderId, name: &[u8]) -> Option<FolderId> {
        self.folders.get(&parent)?.children.get(name).copied()
    }
    /// Entradas da última listagem (sem ordem de exibição), ou `None` se a pasta ainda
    /// não foi listada ou está em erro. Exceção: com "volume indisponível", a última
    /// listagem continua aqui, e [`Project::error`] diz que ela não é atual (C4).
    pub fn entries(&self, id: FolderId) -> Option<Vec<&Entry>> {
        Some(self.folders.get(&id)?.entries.as_ref()?.values().collect())
    }
    pub fn error(&self, id: FolderId) -> Option<&ListError> {
        self.folders.get(&id)?.error.as_ref()
    }
    pub fn is_expanded(&self, id: FolderId) -> bool {
        self.folders.get(&id).is_some_and(|f| f.expanded)
    }
    pub fn is_dirty(&self, id: FolderId) -> bool {
        self.folders.get(&id).is_some_and(|f| f.dirty || f.in_flight())
    }
    pub fn observation(&self, id: FolderId) -> Option<Observation> {
        self.folders.get(&id).map(|f| f.observation)
    }
    /// Depois de uma perda de eventos, a árvore inteira fica "verificando" até reler
    /// tudo o que é conhecido (RB5).
    pub fn is_verifying_all(&self) -> bool {
        self.loss_pending
    }
    /// Pastas com observador do orçamento (pasta ampla): o adaptador kqueue abre um
    /// descritor para cada uma e fecha os das que saíram da lista.
    pub fn observed_folders(&self) -> Vec<FolderId> {
        let mut v: Vec<FolderId> = self.folders.iter().filter(|(_, f)| f.observation == Observation::Observed).map(|(id, _)| *id).collect();
        v.sort();
        v
    }

    /// Classificação das entradas da pasta, na ordem de [`Project::entries`] (ADR 0007, Q5).
    pub fn entry_classes(&self, id: FolderId) -> Option<&[EntryClass]> {
        let f = self.folders.get(&id)?;
        f.entries.as_ref()?;
        Some(&f.classes)
    }

    /// Regras de exclusão em uso (ADR 0007).
    pub fn ignore_rules(&self) -> &IgnoreRules {
        &self.rules
    }

    /// Sensibilidade a maiúsculas dos volumes vistos nas listagens (ADR 0007, Q3).
    pub fn volume_cases(&self) -> &VolumeCases {
        &self.cases
    }

    /// Pastas amplas cujo `.gitignore` tem observador próprio do orçamento: (pasta,
    /// identificador do arquivo). O adaptador kqueue abre um descritor `O_EVTONLY` para
    /// cada um, confere o identificador e fecha os que saíram da lista.
    pub fn observed_rule_files(&self) -> Vec<(FolderId, u64)> {
        let mut v: Vec<(FolderId, u64)> = self.folders.iter().filter(|(_, f)| f.rule_watch).filter_map(|(id, f)| Some((*id, f.rule_file_id()?))).collect();
        v.sort();
        v
    }

    /// O adaptador não conseguiu abrir o observador do `.gitignore` (por exemplo,
    /// `EMFILE`): a pasta inteira fica "não observada" (possivelmente desatualizada) e os
    /// dois descritores voltam ao orçamento; nada a observa de outro jeito sem aviso.
    pub fn rule_watch_failed(&mut self, id: FolderId, budget: &mut DescriptorBudget) -> bool {
        match self.folders.get_mut(&id) {
            Some(f) if f.rule_watch => {
                f.rule_watch = false;
                budget.release();
                if f.observation == Observation::Observed {
                    f.observation = Observation::NotObserved;
                    budget.release();
                }
                true
            }
            _ => false,
        }
    }

    /// Identificador da pasta no sistema de arquivos, como listado na pasta pai (0 para a
    /// raiz, que tem a identidade própria do A2). O adaptador confere que o descritor que
    /// abriu é desta pasta.
    pub fn folder_file_id(&self, id: FolderId) -> Option<u64> {
        self.folders.get(&id).map(|f| f.file_id)
    }

    /// O adaptador não conseguiu abrir o observador (por exemplo, `EMFILE`): o
    /// observador volta ao orçamento e a pasta fica "não observada", nunca observada de
    /// outro jeito sem aviso (seção 6.2).
    pub fn observation_failed(&mut self, id: FolderId, budget: &mut DescriptorBudget) -> bool {
        match self.folders.get_mut(&id) {
            Some(f) if f.observation == Observation::Observed => {
                f.observation = Observation::NotObserved;
                budget.release();
                if f.rule_watch {
                    f.rule_watch = false;
                    budget.release();
                }
                true
            }
            _ => false,
        }
    }

    /// Nomes da pasta a partir da raiz.
    pub fn components(&self, id: FolderId) -> Option<Vec<Vec<u8>>> {
        let mut out = Vec::new();
        let mut cur = self.folders.get(&id)?;
        while let Some(p) = cur.parent {
            out.push(cur.name.clone());
            cur = self.folders.get(&p)?;
        }
        out.reverse();
        Some(out)
    }

    /// Expande a subpasta `name` de `parent`. Só entradas do tipo pasta (links nunca).
    pub fn expand(&mut self, parent: FolderId, name: &[u8], budget: &mut DescriptorBudget) -> Result<FolderId, ModelError> {
        if self.closed {
            return Err(ModelError::Closed);
        }
        let p = self.folders.get(&parent).ok_or(ModelError::UnknownFolder)?;
        let entry = p.entries.as_ref().and_then(|e| e.get(name)).ok_or(ModelError::NoSuchEntry)?;
        if entry.kind != EntryKind::Directory {
            return Err(ModelError::NotExpandable);
        }
        let file_id = entry.file_id;
        if let Some(&id) = p.children.get(name) {
            self.folders.get_mut(&id).expect("filho conhecido").expanded = true;
            return Ok(id);
        }
        let id = FolderId(self.next_id);
        self.next_id += 1;
        let observation = observation_for(self.broad, budget);
        self.folders.insert(id, Folder::new(Some(parent), name.to_vec(), file_id, observation));
        self.folders.get_mut(&parent).expect("pai conhecido").children.insert(name.to_vec(), id);
        Ok(id)
    }

    /// Recolhe a pasta. Numa pasta ampla, ela e todos os descendentes saem do modelo e
    /// os observadores voltam ao orçamento; num projeto comum, ela só deixa de estar
    /// expandida.
    pub fn collapse(&mut self, id: FolderId, budget: &mut DescriptorBudget) -> Result<Vec<FolderId>, ModelError> {
        if self.closed {
            return Err(ModelError::Closed);
        }
        if self.roots.contains(&id) {
            return Err(ModelError::Root);
        }
        if !self.folders.contains_key(&id) {
            return Err(ModelError::UnknownFolder);
        }
        if self.broad {
            let dropped = self.drop_subtree(id, budget);
            self.refresh_classes(&[], &mut Vec::new(), budget);
            Ok(dropped)
        } else {
            self.folders.get_mut(&id).expect("conhecida").expanded = false;
            Ok(Vec::new())
        }
    }

    /// "Atualizar": relê a pasta e, se ela estiver sem observador, tenta observá-la ao
    /// terminar a releitura.
    pub fn refresh(&mut self, id: FolderId) -> Result<(), ModelError> {
        let f = self.folders.get_mut(&id).ok_or(ModelError::UnknownFolder)?;
        f.dirty = true;
        f.refresh = true;
        Ok(())
    }

    /// Aviso de uma pasta (adaptador kqueue): marca para reler.
    pub fn mark_dirty(&mut self, id: FolderId) -> bool {
        match self.folders.get_mut(&id) {
            Some(f) if !self.closed => {
                f.dirty = true;
                true
            }
            _ => false,
        }
    }

    /// Caminho de evento (FSEvents), comparado em bytes com as pastas conhecidas: a pasta
    /// que contém o item e depois o próprio caminho. Devolve se algo foi marcado; um
    /// caminho desconhecido é descartado inteiro (seção 5.2).
    pub fn mark_dirty_path(&mut self, root_path: &[u8], event_path: &[u8]) -> bool {
        if self.closed {
            return false;
        }
        let Some(rel) = relative_components(root_path, event_path) else { return false };
        let mut marked = false;
        if rel.is_empty() {
            return self.mark_dirty(self.primary_root());
        }
        if let Some(parent) = self.walk(&rel[..rel.len() - 1]) {
            marked |= self.mark_listed(parent);
        }
        if let Some(own) = self.walk(&rel) {
            marked |= self.mark_listed(own);
        }
        marked
    }

    /// `MustScanSubDirs`: relê a subárvore conhecida a partir da pasta conhecida mais
    /// funda no caminho.
    pub fn must_scan_subdirs(&mut self, root_path: &[u8], event_path: &[u8]) -> bool {
        if self.closed {
            return false;
        }
        let Some(rel) = relative_components(root_path, event_path) else { return false };
        let mut deepest = self.primary_root();
        let mut cur = deepest;
        for name in &rel {
            match self.child(cur, name) {
                Some(next) => {
                    cur = next;
                    deepest = next;
                }
                None => break,
            }
        }
        for id in self.subtree(deepest) {
            self.mark_listed(id);
        }
        true
    }

    /// Perda de eventos (ou `RootChanged`): relê tudo o que é conhecido; até lá, a árvore
    /// inteira está "verificando".
    pub fn signal_loss(&mut self) {
        if self.closed {
            return;
        }
        for f in self.folders.values_mut() {
            f.dirty = true;
        }
        self.loss_pending = true;
    }

    /// Pedidos de listagem para as pastas marcadas, das mais rasas para as mais fundas.
    pub fn take_requests(&mut self) -> Vec<ListRequest> {
        if self.closed {
            return Vec::new();
        }
        // No máximo uma listagem pendente por pasta (P7, regra A): uma chamada presa no
        // sistema não pode ser interrompida, e uma tentativa nova só ficaria presa junto.
        // A pasta continua marcada e é pedida de novo quando o resultado pendente chegar.
        let mut ids: Vec<FolderId> = self.folders.iter().filter(|(_, f)| f.dirty && !f.in_flight()).map(|(id, _)| *id).collect();
        ids.sort_by_key(|id| (self.depth(*id), *id));
        let mut out = Vec::with_capacity(ids.len());
        for id in ids {
            let components = self.components(id).expect("pasta conhecida");
            let read_rules = self.reads_rules(id);
            let f = self.folders.get_mut(&id).expect("pasta conhecida");
            f.dirty = false;
            f.requested_seq += 1;
            out.push(ListRequest { generation: self.generation, folder: id, seq: f.requested_seq, components, read_rules });
        }
        out
    }

    /// Aplica um lote de resultados (T4). Resultados que não valem mais são descartados.
    pub fn apply(&mut self, results: Vec<ListResult>, budget: &mut DescriptorBudget) -> Changes {
        let mut changes = Changes::default();
        // Entradas criadas e removidas no lote, para casar movimentações de pastas
        // conhecidas entre pastas pai diferentes.
        let mut removed_dirs: Vec<(FolderId, Vec<u8>, u64)> = Vec::new();
        let mut created_dirs: Vec<(FolderId, Vec<u8>, u64)> = Vec::new();
        // Das pastas mais rasas para as mais fundas: a renomeação de uma pasta é vista
        // antes do resultado (pelo caminho antigo) de uma subpasta dela.
        // Regra A (P7/P8): só há uma listagem pendente por pasta; a devolução de cada pedido é
        // registrada, e o que foi pedido por um caminho que não vale mais é descartado.
        let mut ready: Vec<ListResult> = Vec::with_capacity(results.len());
        // Pastas listadas neste lote, com a classificação anterior por nome.
        let mut listed_now: Vec<(FolderId, HashMap<Vec<u8>, EntryClass>)> = Vec::new();
        for r in results {
            let usable = !self.closed && r.generation == self.generation && self.folders.get(&r.folder).is_some_and(|f| r.seq > f.applied_seq && r.seq <= f.requested_seq);
            if !usable {
                ready.push(r); // descartado adiante, como sempre
                continue;
            }
            let f = self.folders.get_mut(&r.folder).expect("usável");
            f.returned_seq = f.returned_seq.max(r.seq);
            if r.seq <= f.stale_seq {
                changes.discarded += 1; // pelo caminho antigo: não vale mais
                continue;
            }
            ready.push(r);
        }
        let mut results = ready;
        results.sort_by_key(|r| (self.depth(r.folder), r.folder));
        for r in results {
            // `stale_seq`: o caminho da pasta mudou neste mesmo lote (invalidate_paths).
            let valid = !self.closed && r.generation == self.generation && self.folders.get(&r.folder).is_some_and(|f| r.seq > f.applied_seq.max(f.stale_seq) && r.seq <= f.requested_seq);
            if !valid {
                changes.discarded += 1;
                continue;
            }
            let id = r.folder;
            let seq = r.seq;
            let (outcome, rules, volume) = (r.outcome, r.rules, r.volume);
            match outcome {
                Err(e) => {
                    let volume = e == ListError::VolumeUnavailable;
                    let (children, parent) = {
                        let f = self.folders.get_mut(&id).expect("válida");
                        f.applied_seq = seq;
                        // Volume indisponível (C4): o modelo não é apagado nem tratado como
                        // exclusão. A última listagem fica, marcada pelo erro (nunca
                        // apresentada como atual), até uma listagem bem-sucedida.
                        if !volume {
                            f.entries = None;
                            f.classes.clear();
                        }
                        f.error = Some(e.clone());
                        (f.children.values().copied().collect::<Vec<_>>(), f.parent)
                    };
                    if volume {
                        // As subpastas também ficam: o volume pode voltar.
                    } else if e == ListError::NotFound {
                        // A pasta pode só ter mudado de nome ou de lugar: as subpastas
                        // ficam até a releitura da pasta pai decidir (remoção derruba a
                        // subárvore; renomeação ou movimentação a acompanha e relê).
                        if let Some(p) = parent {
                            self.mark_listed(p);
                        }
                    } else {
                        for c in children {
                            changes.dropped.extend(self.drop_subtree(c, budget));
                        }
                    }
                    changes.errors.push((id, e));
                }
                Ok(list) => {
                    let new: BTreeMap<Vec<u8>, Entry> = list.into_iter().map(|e| (e.name.clone(), e)).collect();
                    let (fc, renames) = {
                        let f = self.folders.get_mut(&id).expect("válida");
                        f.applied_seq = seq;
                        f.error = None;
                        let old = f.entries.take();
                        let old_classes: HashMap<Vec<u8>, EntryClass> = match &old {
                            Some(o) if o.len() == f.classes.len() => o.keys().cloned().zip(std::mem::take(&mut f.classes)).collect(),
                            _ => HashMap::new(),
                        };
                        listed_now.push((id, old_classes));
                        if f.rules != rules {
                            f.rules = rules;
                            self.rules_stale = true;
                        }
                        if let Some((dev, case)) = volume {
                            f.case = Some(case);
                            self.cases.record(dev, case);
                        }
                        let (fc, renames) = diff(id, old.as_ref(), &new);
                        f.entries = Some(new);
                        if f.refresh && f.observation == Observation::NotObserved && !f.in_flight() && budget.try_acquire() {
                            f.observation = Observation::Observed;
                        }
                        if !f.in_flight() {
                            f.refresh = false;
                        }
                        (fc, renames)
                    };
                    // Renomeação dentro da pasta: o nó da subpasta acompanha.
                    for (old_name, new_name) in &renames {
                        self.rename_child(id, old_name, new_name);
                    }
                    // Substituição: a pasta é outra; o nó antigo sai.
                    for name in &fc.replaced {
                        if let Some(c) = self.child(id, name) {
                            changes.dropped.extend(self.drop_subtree(c, budget));
                        }
                    }
                    for name in &fc.removed {
                        if let Some(c) = self.child(id, name) {
                            removed_dirs.push((id, name.clone(), self.folders[&c].file_id));
                        }
                    }
                    let f = &self.folders[&id];
                    for name in &fc.created {
                        let e = &f.entries.as_ref().expect("listada")[name];
                        if e.kind == EntryKind::Directory {
                            created_dirs.push((id, name.clone(), e.file_id));
                        }
                    }
                    changes.folders.push(fc);
                }
            }
        }
        // Movimentação entre pastas conhecidas: mesmo identificador removido de uma e
        // criado em outra. Com uma listagem pendente por pasta (regra A), origem e destino
        // podem voltar em lotes diferentes; por isso a pasta conhecida que sumiu procura o
        // destino neste lote, depois nas pastas já listadas, e, sem destino ainda, fica
        // órfã (o mesmo nó, com a expansão) enquanto houver releitura pendente (P8).
        for (from, name, file_id) in removed_dirs {
            let Some(node) = self.child(from, &name) else { continue };
            let in_batch = created_dirs.iter().position(|(to, _, fid)| *fid == file_id && *to != from && self.folders.contains_key(to) && !self.subtree(node).contains(to));
            let dest = match in_batch {
                Some(i) => {
                    let (to, new_name, _) = created_dirs.remove(i);
                    Some((to, new_name))
                }
                None => self.listed_destination(node, from, file_id),
            };
            match dest {
                Some((to, new_name)) => self.move_node(node, from, &name, to, new_name, &mut changes),
                None if self.anything_pending() => self.orphans.push((node, from, name.clone(), file_id)),
                None => changes.dropped.extend(self.drop_subtree(node, budget)),
            }
        }
        // Pastas criadas neste lote que são órfãs de lotes anteriores: movimentação.
        for (to, new_name, fid) in created_dirs {
            let Some(i) = self.orphans.iter().position(|(node, _, _, f)| *f == fid && self.folders.contains_key(node) && !self.subtree(*node).contains(&to)) else { continue };
            let (node, from, old_name, _) = self.orphans.remove(i);
            if self.folders.contains_key(&to) && self.child(to, &new_name).is_none() {
                self.move_node(node, from, &old_name, to, new_name, &mut changes);
            }
        }
        // Sem nada pendente, a órfã não vai aparecer em outro lugar: sai do modelo.
        self.orphans.retain(|(node, _, _, _)| self.folders.contains_key(node));
        if !self.orphans.is_empty() && !self.anything_pending() {
            for (node, _, _, _) in std::mem::take(&mut self.orphans) {
                if self.folders.contains_key(&node) {
                    changes.dropped.extend(self.drop_subtree(node, budget));
                }
            }
        }
        if self.loss_pending && self.folders.values().all(|f| !f.dirty && !f.in_flight()) {
            self.loss_pending = false;
        }
        let mut reclassified = Vec::new();
        self.refresh_classes(&listed_now, &mut reclassified, budget);
        changes.reclassified = reclassified;
        changes
    }

    /// Encerra o projeto (T5): devolve os observadores ao orçamento e libera o modelo.
    /// Resultados que chegarem depois são descartados.
    pub fn close(&mut self, budget: &mut DescriptorBudget) {
        if self.closed {
            return;
        }
        self.closed = true;
        for f in self.folders.values() {
            if f.observation == Observation::Observed {
                budget.release();
            }
            if f.rule_watch {
                budget.release();
            }
        }
        self.folders.clear();
    }

    // --- interno -------------------------------------------------------------------

    fn mark_listed(&mut self, id: FolderId) -> bool {
        match self.folders.get_mut(&id) {
            Some(f) if f.entries.is_some() || f.in_flight() || f.error.is_some() => {
                f.dirty = true;
                true
            }
            _ => false,
        }
    }

    fn walk(&self, components: &[Vec<u8>]) -> Option<FolderId> {
        let mut cur = self.primary_root();
        for name in components {
            cur = self.child(cur, name)?;
        }
        Some(cur)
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

    fn drop_subtree(&mut self, id: FolderId, budget: &mut DescriptorBudget) -> Vec<FolderId> {
        let ids = self.subtree(id);
        if let Some(parent) = self.folders.get(&id).and_then(|f| f.parent) {
            let name = self.folders[&id].name.clone();
            if let Some(p) = self.folders.get_mut(&parent) {
                p.children.remove(&name);
            }
        }
        for d in &ids {
            if let Some(f) = self.folders.remove(d) {
                if f.observation == Observation::Observed {
                    budget.release();
                }
                if f.rule_watch {
                    budget.release();
                }
                if f.rules.is_some() {
                    self.rules_stale = true;
                }
            }
        }
        ids
    }

    fn rename_child(&mut self, parent: FolderId, old: &[u8], new: &[u8]) {
        let Some(p) = self.folders.get_mut(&parent) else { return };
        let Some(node) = p.children.remove(old) else { return };
        p.children.insert(new.to_vec(), node);
        if let Some(n) = self.folders.get_mut(&node) {
            n.name = new.to_vec();
        }
        self.invalidate_paths(node);
        self.rules_stale = true;
    }

    /// Um pedido voltou sem resultado aplicável (a raiz ainda não estava conferida): deixa
    /// de estar pendente (regra A) e a pasta continua marcada, para ser relida depois.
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

    /// Há pasta marcada para releitura ou com listagem pendente.
    fn anything_pending(&self) -> bool {
        self.folders.values().any(|f| f.dirty || f.in_flight())
    }

    /// Uma pasta já listada que tem, sem nó, uma pasta com este identificador: o destino de
    /// uma movimentação cujo lado do destino voltou num lote anterior.
    fn listed_destination(&self, node: FolderId, from: FolderId, file_id: u64) -> Option<(FolderId, Vec<u8>)> {
        let inside = self.subtree(node);
        for (id, f) in &self.folders {
            if *id == from || inside.contains(id) {
                continue;
            }
            let Some(entries) = f.entries.as_ref() else { continue };
            for (name, e) in entries {
                if e.kind == EntryKind::Directory && e.file_id == file_id && !f.children.contains_key(name) {
                    return Some((*id, name.clone()));
                }
            }
        }
        None
    }

    fn move_node(&mut self, node: FolderId, from: FolderId, name: &[u8], to: FolderId, new_name: Vec<u8>, changes: &mut Changes) {
        if let Some(f) = self.folders.get_mut(&from)
            && f.children.get(name) == Some(&node)
        {
            f.children.remove(name);
        }
        self.folders.get_mut(&to).expect("destino").children.insert(new_name.clone(), node);
        let n = self.folders.get_mut(&node).expect("nó");
        n.parent = Some(to);
        n.name = new_name;
        self.invalidate_paths(node);
        self.rules_stale = true;
        changes.moved.push(node);
    }

    /// A pasta pode ler o próprio `.gitignore`: não está dentro de `.git` nem é excluída
    /// (ou ocultada) na classificação da pasta pai (ADR 0007, Q5).
    fn reads_rules(&self, id: FolderId) -> bool {
        let Some(f) = self.folders.get(&id) else { return true };
        let mut cur = f;
        while let Some(p) = cur.parent {
            if cur.name == b".git" {
                return false;
            }
            cur = match self.folders.get(&p) {
                Some(x) => x,
                None => return true,
            };
        }
        let Some(parent) = f.parent.and_then(|p| self.folders.get(&p)) else { return true };
        let Some(entries) = parent.entries.as_ref() else { return true };
        if entries.len() != parent.classes.len() {
            return true;
        }
        match entries.keys().position(|k| *k == f.name) {
            Some(i) => !matches!(parent.classes[i].exclusion, EntryExclusion::Excluded | EntryExclusion::ExcludedInherited | EntryExclusion::HiddenByPuga),
            None => true,
        }
    }

    /// Refaz as regras a partir dos `.gitignore` das pastas que podem lê-los.
    fn rebuild_rules(&mut self) {
        let mut rules = IgnoreRules::new();
        let ids: Vec<FolderId> = self.folders.iter().filter(|(_, f)| f.rules.is_some()).map(|(id, _)| *id).collect();
        for id in ids {
            if !self.reads_rules(id) {
                continue;
            }
            if let (Some(c), Some(outcome)) = (self.components(id), self.folders[&id].rules.clone()) {
                rules.set(&c, outcome);
            }
        }
        self.rules = rules;
        self.rules_stale = false;
    }

    /// Classificação das entradas de uma pasta listada (ADR 0007, Q5).
    fn classify_folder(&self, id: FolderId) -> Vec<EntryClass> {
        let Some(f) = self.folders.get(&id) else { return Vec::new() };
        let Some(entries) = f.entries.as_ref() else { return Vec::new() };
        let comps = self.components(id).unwrap_or_default();
        let fold = f.case.map_or(Fold::Insensitive, CaseSensitivity::fold);
        // Dentro de `.git` (visível com ⇧⌘.), nada de regras: como na parte 1.
        let in_git = comps.iter().any(|c| c == b".git");
        // Pasta inteira excluída: todas as entradas herdam a mesma regra.
        let own = if in_git || comps.is_empty() {
            None
        } else {
            match self.rules.match_rules(&comps, EntryKind::Directory, fold) {
                RuleMatch::Excluded { rule, .. } => Some(Arc::new(rule)),
                _ => None,
            }
        };
        let mut path = comps.clone();
        entries
            .values()
            .map(|e| {
                if ignore::is_hidden_by_puga(&e.name) {
                    return EntryClass { exclusion: EntryExclusion::HiddenByPuga, rule: None };
                }
                if in_git {
                    return EntryClass::NONE;
                }
                if let Some(r) = &own {
                    return EntryClass { exclusion: EntryExclusion::ExcludedInherited, rule: Some(r.clone()) };
                }
                path.push(e.name.clone());
                let m = self.rules.match_rules(&path, e.kind, fold);
                path.pop();
                match m {
                    RuleMatch::None => EntryClass::NONE,
                    RuleMatch::Negated(r) => EntryClass { exclusion: EntryExclusion::Included, rule: Some(Arc::new(r)) },
                    RuleMatch::Excluded { rule, inherited } => EntryClass {
                        exclusion: if inherited { EntryExclusion::ExcludedInherited } else { EntryExclusion::Excluded },
                        rule: Some(Arc::new(rule)),
                    },
                }
            })
            .collect()
    }

    /// Recalcula a classificação: das pastas listadas no lote e, se as regras mudaram, de
    /// todas as listadas. Devolve em `reclassified` as pastas em que alguma entrada que
    /// continua lá mudou de classificação. Depois, acerta os observadores de `.gitignore`
    /// das pastas amplas.
    fn refresh_classes(&mut self, listed_now: &[(FolderId, HashMap<Vec<u8>, EntryClass>)], reclassified: &mut Vec<FolderId>, budget: &mut DescriptorBudget) {
        let all = self.rules_stale;
        if all {
            self.rebuild_rules();
        }
        let batch: HashMap<FolderId, &HashMap<Vec<u8>, EntryClass>> = listed_now.iter().map(|(id, m)| (*id, m)).collect();
        let mut ids: Vec<FolderId> = if all {
            self.folders.iter().filter(|(_, f)| f.entries.is_some()).map(|(id, _)| *id).collect()
        } else {
            batch.keys().copied().filter(|id| self.folders.get(id).is_some_and(|f| f.entries.is_some())).collect()
        };
        // Das mais rasas para as mais fundas: `reads_rules` usa a classificação da pai.
        ids.sort_by_key(|id| (self.depth(*id), *id));
        for id in ids {
            let new = self.classify_folder(id);
            let f = self.folders.get_mut(&id).expect("listada");
            let entries = f.entries.as_ref().expect("listada");
            let changed = match batch.get(&id) {
                Some(old) => entries.keys().zip(&new).any(|(name, c)| old.get(name).is_some_and(|o| o != c)),
                None => f.classes.len() == new.len() && f.classes != new,
            };
            f.classes = new;
            if changed {
                reclassified.push(id);
            }
        }
        if self.broad {
            let ids: Vec<FolderId> = self.folders.keys().copied().collect();
            for id in ids {
                self.settle_rule_watch(id, budget);
            }
        }
    }

    /// Pasta ampla observada com um `.gitignore` regular cujas regras valem: o arquivo
    /// precisa de um observador próprio, contado no mesmo orçamento do kqueue. Pasta e
    /// arquivo vão juntos: sem orçamento para os dois, a pasta fica "não observada"
    /// (possivelmente desatualizada), como em qualquer falta de orçamento (seção 6.2).
    fn settle_rule_watch(&mut self, id: FolderId, budget: &mut DescriptorBudget) {
        let Some(f) = self.folders.get(&id) else { return };
        let candidate = f.observation == Observation::Observed && f.rule_file_id().is_some();
        if !candidate && !f.rule_watch {
            return;
        }
        let want = candidate && self.reads_rules(id);
        let f = self.folders.get_mut(&id).expect("conhecida");
        if want && !f.rule_watch {
            if budget.try_acquire() {
                f.rule_watch = true;
            } else {
                f.observation = Observation::NotObserved;
                budget.release();
            }
        } else if !want && f.rule_watch {
            f.rule_watch = false;
            budget.release();
        }
    }

    /// O caminho da pasta mudou (renomeação ou movimentação): listagens em andamento
    /// pelo caminho antigo, dela e das subpastas, não valem mais e são relidas pelo
    /// caminho novo. Pastas cujo último resultado foi um erro também são relidas: o erro
    /// pode ter vindo do caminho antigo num lote anterior (o "não encontrada" de uma
    /// subpasta chega antes da renomeação da pai). Sem isso, a pasta ficaria presa num
    /// erro que não é dela.
    fn invalidate_paths(&mut self, id: FolderId) {
        for d in self.subtree(id) {
            if let Some(f) = self.folders.get_mut(&d) {
                // Pedido ainda não aplicado (em andamento, guardado ou devolvido neste lote):
                // foi feito pelo caminho antigo. Continua contando como pendente até a chamada
                // voltar (regra A), e o resultado é descartado.
                let unapplied = f.requested_seq > f.applied_seq;
                if unapplied {
                    f.stale_seq = f.requested_seq;
                }
                if unapplied || f.error.is_some() {
                    f.dirty = true;
                }
            }
        }
    }
}

fn observation_for(broad: bool, budget: &mut DescriptorBudget) -> Observation {
    if !broad {
        Observation::ByStream
    } else if budget.try_acquire() {
        Observation::Observed
    } else {
        Observation::NotObserved
    }
}

/// Componentes do caminho de evento relativos à raiz, comparando bytes. `None` se o
/// caminho não está abaixo da raiz.
fn relative_components(root: &[u8], path: &[u8]) -> Option<Vec<Vec<u8>>> {
    let root = if root.len() > 1 && root.ends_with(b"/") { &root[..root.len() - 1] } else { root };
    let rest = path.strip_prefix(root)?;
    let rest = if root == b"/" || rest.is_empty() { rest } else { rest.strip_prefix(b"/")? };
    Some(rest.split(|&b| b == b'/').filter(|c| !c.is_empty()).map(|c| c.to_vec()).collect())
}

/// Diferença entre duas listagens da mesma pasta (T4). Devolve as mudanças e as
/// renomeações dentro da pasta (mesmo identificador e tipo, nome novo).
type Entries = BTreeMap<Vec<u8>, Entry>;
type Renames = Vec<(Vec<u8>, Vec<u8>)>;

fn diff(id: FolderId, old: Option<&Entries>, new: &Entries) -> (FolderChanges, Renames) {
    let mut fc = FolderChanges { folder: Some(id), first_listing: old.is_none(), ..FolderChanges::default() };
    let Some(old) = old else {
        fc.created = new.keys().cloned().collect();
        return (fc, Vec::new());
    };
    let mut removed: Vec<&Entry> = Vec::new();
    for (name, e) in old {
        match new.get(name) {
            None => removed.push(e),
            Some(n) if n.file_id != e.file_id || n.kind != e.kind => fc.replaced.push(name.clone()),
            Some(_) => {}
        }
    }
    let mut created: Vec<&Entry> = new.iter().filter(|(name, _)| !old.contains_key(*name)).map(|(_, e)| e).collect();
    let mut renames = Vec::new();
    removed.retain(|r| {
        if let Some(i) = created.iter().position(|c| c.file_id == r.file_id && c.kind == r.kind) {
            let c = created.remove(i);
            renames.push((r.name.clone(), c.name.clone()));
            false
        } else {
            true
        }
    });
    fc.removed = removed.into_iter().map(|e| e.name.clone()).collect();
    fc.created = created.into_iter().map(|e| e.name.clone()).collect();
    fc.renamed = renames.clone();
    (fc, renames)
}
