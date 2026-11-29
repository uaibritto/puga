//! Fronteira do projeto (Bloco 8, P2; ADR 0006 e ADR 0002).
//!
//! Só converte tipos entre `orka_core::project` e o Swift; nenhuma regra mora aqui.
//! - **Nomes e caminhos atravessam em bytes** (`Vec<u8>` ↔ `Data`), nunca como `String`:
//!   nada é normalizado nem convertido no caminho (RB4).
//! - **Volume empacotado** (ADR 0002): entradas de pasta, nomes de mudanças, componentes
//!   e lotes de caminhos de evento atravessam num `Data` só, nunca um registro por item.
//!   Formatos em [`pack`]. Pedidos de listagem e mudanças por pasta são poucos por lote:
//!   vão como registros pequenos.
//! - **Listagens** rodam numa thread de fundo do Swift ([`ProjectRoot::list`]) e o
//!   resultado fica no Rust, num objeto opaco ([`ProjectListing`]), até ser aplicado:
//!   as entradas não atravessam a fronteira duas vezes. Cada resultado só pode ser
//!   aplicado uma vez.
//! - **Erros** são enums tipados; dados malformados vindos do Swift viram `Malformed`,
//!   nunca pânico.
//! - **Privacidade (§5.2):** os caminhos de evento de [`ProjectModel::mark_dirty_paths`]
//!   só são comparados e descartados; nada é guardado, registrado ou contado por caminho.
//! - A reserva de descritores é **parâmetro de quem chama** (valores provisórios, C3).

use std::os::fd::OwnedFd;
use std::sync::{Arc, Mutex, MutexGuard};

use orka_core::project::budget::{self, DescriptorBudget};
use orka_core::project::listing::{Entry, EntryKind, ListError};
use orka_core::project::root::{RootCheck, RootHandle, RootOpenError};
use orka_core::project::{Changes, EntryExclusion, FolderId, Generation, ListRequest, ListResult, ModelError, Observation, Project, broad};

/// Formatos empacotados (todos os inteiros em little-endian).
///
/// - **Nomes:** repetição de `u32` (tamanho) + bytes.
/// - **Entradas:** repetição de `u8` (tipo: 0 pasta, 1 arquivo, 2 link, 3 outro) + `u64`
///   (identificador) + `u32` (tamanho) + bytes do nome.
/// - **Renomeações:** nomes em pares (antigo, novo).
/// - **Entradas classificadas** (ADR 0007): repetição de `u8` (tipo) + `u8`
///   (classificação: 0 sem marca, 1 incluída por negação, 2 excluída, 3 excluída por
///   estar numa pasta excluída, 4 ocultada pelo Puga) + `u64` (identificador) + `u32`
///   (índice da regra em `FolderEntries::rules`, ou `u32::MAX`) + `u32` (tamanho) + bytes
///   do nome.
pub mod pack {
    use super::{Entry, EntryKind};
    use orka_core::project::EntryExclusion;

    pub fn exclusion_code(e: EntryExclusion) -> u8 {
        match e {
            EntryExclusion::None => 0,
            EntryExclusion::Included => 1,
            EntryExclusion::Excluded => 2,
            EntryExclusion::ExcludedInherited => 3,
            EntryExclusion::HiddenByPuga => 4,
        }
    }

    pub fn names<'a>(names: impl IntoIterator<Item = &'a Vec<u8>>) -> Vec<u8> {
        let mut out = Vec::new();
        for n in names {
            out.extend_from_slice(&(n.len() as u32).to_le_bytes());
            out.extend_from_slice(n);
        }
        out
    }

    /// Desempacota nomes; `None` se o formato estiver errado.
    pub fn unnames(mut data: &[u8]) -> Option<Vec<Vec<u8>>> {
        let mut out = Vec::new();
        while !data.is_empty() {
            let len = u32::from_le_bytes(data.get(..4)?.try_into().ok()?) as usize;
            data = &data[4..];
            out.push(data.get(..len)?.to_vec());
            data = &data[len..];
        }
        Some(out)
    }

    pub fn kind_code(k: EntryKind) -> u8 {
        match k {
            EntryKind::Directory => 0,
            EntryKind::File => 1,
            EntryKind::Symlink => 2,
            EntryKind::Other => 3,
        }
    }

    pub fn entries<'a>(entries: impl IntoIterator<Item = &'a Entry>) -> Vec<u8> {
        let mut out = Vec::new();
        for e in entries {
            out.push(kind_code(e.kind));
            out.extend_from_slice(&e.file_id.to_le_bytes());
            out.extend_from_slice(&(e.name.len() as u32).to_le_bytes());
            out.extend_from_slice(&e.name);
        }
        out
    }
}

// ───────────── tipos da fronteira ─────────────

/// Descritor da raiz emprestado ao adaptador (não deve ser fechado por ele).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct RootWatchDescriptor {
    pub fd: i32,
    pub generation: u64,
}

/// Por que uma listagem falhou. "Volume indisponível" só quando o sistema informa.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ListFailureKind {
    PermissionDenied,
    NotFound,
    NotADirectory,
    VolumeUnavailable,
    Io { code: i32 },
    /// A raiz ainda não foi conferida (ou a última conferência não a encontrou).
    NotVerified,
}

impl From<&ListError> for ListFailureKind {
    fn from(e: &ListError) -> Self {
        match e {
            ListError::PermissionDenied => Self::PermissionDenied,
            ListError::NotFound => Self::NotFound,
            ListError::NotADirectory => Self::NotADirectory,
            ListError::VolumeUnavailable => Self::VolumeUnavailable,
            ListError::Io(code) => Self::Io { code: *code },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ObservationKind {
    /// Projeto comum: o fluxo FSEvents da raiz cobre a pasta.
    ByStream,
    /// Pasta ampla com observador do orçamento.
    Observed,
    /// Pasta ampla sem observador: "possivelmente desatualizada".
    NotObserved,
}

impl From<Observation> for ObservationKind {
    fn from(o: Observation) -> Self {
        match o {
            Observation::ByStream => Self::ByStream,
            Observation::Observed => Self::Observed,
            Observation::NotObserved => Self::NotObserved,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum ModelFailure {
    Closed,
    UnknownFolder,
    NoSuchEntry,
    NotExpandable,
    Root,
    /// Dados empacotados malformados vindos do Swift.
    Malformed,
}

impl std::fmt::Display for ModelFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for ModelFailure {}

impl From<ModelError> for ModelFailure {
    fn from(e: ModelError) -> Self {
        match e {
            ModelError::Closed => Self::Closed,
            ModelError::UnknownFolder => Self::UnknownFolder,
            ModelError::NoSuchEntry => Self::NoSuchEntry,
            ModelError::NotExpandable => Self::NotExpandable,
            ModelError::Root => Self::Root,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum RootOpenFailure {
    NotADirectory,
    NotFound,
    PermissionDenied,
    Other { code: i32 },
}

impl std::fmt::Display for RootOpenFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for RootOpenFailure {}

/// Resultado de uma conferência da raiz (T6, A2). O caminho é só o rótulo.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RootStatus {
    Found { path: Vec<u8>, moved: bool },
    /// "A pasta foi substituída": outra identidade no caminho; nunca aceita.
    Replaced { path: Vec<u8> },
    /// "Pasta não encontrada".
    NotFound { path: Vec<u8> },
    /// "Volume indisponível".
    VolumeGone,
    /// Identidade ilegível: nada é concluído a favor da pasta.
    Unverifiable { path: Vec<u8>, code: i32 },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum BroadKind {
    SystemRoot,
    Home,
    VolumeRoot,
    Container,
}

/// Pedido de listagem (poucos por lote).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ProjectListRequest {
    pub generation: u64,
    pub folder: u32,
    pub seq: u64,
    /// Nomes a partir da raiz, empacotados (vazio: a própria raiz).
    pub components: Vec<u8>,
    /// Ler o `.gitignore` da pasta (ADR 0007, Q5).
    pub read_rules: bool,
}

/// Mudanças numa pasta; os nomes vão empacotados.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FolderChangesData {
    pub folder: u32,
    pub first_listing: bool,
    pub created: Vec<u8>,
    pub removed: Vec<u8>,
    /// Pares (antigo, novo).
    pub renamed: Vec<u8>,
    pub replaced: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FolderFailure {
    pub folder: u32,
    pub error: ListFailureKind,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ProjectChanges {
    pub folders: Vec<FolderChangesData>,
    pub moved: Vec<u32>,
    pub dropped: Vec<u32>,
    /// Pastas em que a classificação de alguma entrada mudou (ADR 0007, Q5).
    pub reclassified: Vec<u32>,
    pub errors: Vec<FolderFailure>,
    /// Resultados que não valem mais (geração encerrada, pasta fora do modelo, mais
    /// antigos que o aplicado, ou já aplicados).
    pub discarded: u64,
}

impl From<Changes> for ProjectChanges {
    fn from(c: Changes) -> Self {
        ProjectChanges {
            folders: c
                .folders
                .into_iter()
                .map(|f| FolderChangesData {
                    folder: f.folder.map_or(0, FolderId::raw),
                    first_listing: f.first_listing,
                    created: pack::names(&f.created),
                    removed: pack::names(&f.removed),
                    renamed: pack::names(f.renamed.iter().flat_map(|(a, b)| [a, b])),
                    replaced: pack::names(&f.replaced),
                })
                .collect(),
            moved: c.moved.into_iter().map(FolderId::raw).collect(),
            dropped: c.dropped.into_iter().map(FolderId::raw).collect(),
            reclassified: c.reclassified.into_iter().map(FolderId::raw).collect(),
            errors: c.errors.iter().map(|(id, e)| FolderFailure { folder: id.raw(), error: e.into() }).collect(),
            discarded: c.discarded as u64,
        }
    }
}

/// Regra de exclusão de uma ou mais entradas (dica e VoiceOver, ADR 0007, Q5).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EntryRule {
    /// Pasta do `.gitignore`, a partir da raiz (nomes empacotados; vazio: a raiz).
    pub dir: Vec<u8>,
    pub line: u32,
    /// Texto do padrão, como no arquivo.
    pub text: Vec<u8>,
}

/// Entradas de uma pasta com a classificação, lidas de uma vez (coerentes entre si).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FolderEntries {
    /// Formato "entradas classificadas" de [`pack`].
    pub entries: Vec<u8>,
    pub rules: Vec<EntryRule>,
}

/// `.gitignore` de uma pasta ampla com observador próprio (ADR 0007, E2).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct RuleFileWatch {
    pub folder: u32,
    pub file_id: u64,
}

/// Estado de uma pasta para a interface.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FolderStatus {
    pub known: bool,
    pub listed: bool,
    pub expanded: bool,
    /// Marcada para reler ou com releitura em andamento ("verificando" depois do limiar).
    pub verifying: bool,
    pub error: Option<ListFailureKind>,
    pub observation: Option<ObservationKind>,
    pub entry_count: u64,
}

// ───────────── orçamento ─────────────

/// Limite efetivo de descritores do processo (menor entre o flexível e
/// `kern.maxfilesperproc`).
#[uniffi::export]
pub fn descriptor_effective_limit() -> u64 {
    budget::effective_limit()
}

/// `max(0, min(1.024, limite efetivo − reserva))`. A reserva é de quem chama.
#[uniffi::export]
pub fn descriptor_kqueue_budget(effective_limit: u64, reserve: u64) -> u64 {
    budget::kqueue_budget(effective_limit, reserve)
}

/// Orçamento dos observadores das pastas amplas, um no app inteiro.
#[derive(uniffi::Object)]
pub struct ProjectBudget {
    inner: Mutex<DescriptorBudget>,
}

impl ProjectBudget {
    fn get(&self) -> MutexGuard<'_, DescriptorBudget> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[uniffi::export]
impl ProjectBudget {
    #[uniffi::constructor]
    pub fn new(capacity: u64) -> Arc<Self> {
        Arc::new(Self { inner: Mutex::new(DescriptorBudget::new(capacity)) })
    }
    pub fn capacity(&self) -> u64 {
        self.get().capacity()
    }
    pub fn in_use(&self) -> u64 {
        self.get().in_use()
    }
}

// ───────────── raiz ─────────────

#[derive(Clone, Copy, PartialEq, Eq)]
enum LastCheck {
    Never,
    Found,
    Gone,
    Missing,
    Unverifiable,
}

/// Estado visível da raiz: separado da trava da conferência, para que uma conferência
/// presa num volume que não responde não trave listagens nem consultas.
struct RootView {
    /// Pasta conferida na última conferência bem-sucedida (`O_EVTONLY`): base das
    /// listagens. Some em qualquer conferência que não encontre a raiz.
    verified: Option<OwnedFd>,
    last: LastCheck,
    path: Vec<u8>,
    watch: Option<RootWatchDescriptor>,
}

/// Raiz do projeto acompanhada pela identidade (A2).
#[derive(uniffi::Object)]
pub struct ProjectRoot {
    /// Só a conferência usa (pode demorar num volume que não responde).
    handle: Mutex<RootHandle>,
    /// Listagens e consultas usam só esta, sempre por pouco tempo.
    view: Mutex<RootView>,
}

impl ProjectRoot {
    fn view(&self) -> MutexGuard<'_, RootView> {
        self.view.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn handle(&self) -> MutexGuard<'_, RootHandle> {
        self.handle.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn record(&self, handle: &RootHandle, check: RootCheck) -> RootStatus {
        let mut v = self.view();
        v.path = handle.path().to_vec();
        v.watch = handle.watch_fd().map(|(fd, generation)| RootWatchDescriptor { fd, generation });
        match check {
            RootCheck::Found { path, moved, dir } => {
                v.verified = Some(dir);
                v.last = LastCheck::Found;
                RootStatus::Found { path, moved }
            }
            RootCheck::Replaced { path } => {
                v.verified = None;
                v.last = LastCheck::Missing;
                RootStatus::Replaced { path }
            }
            RootCheck::NotFound { path } => {
                v.verified = None;
                v.last = LastCheck::Missing;
                RootStatus::NotFound { path }
            }
            RootCheck::VolumeGone => {
                v.verified = None;
                v.last = LastCheck::Gone;
                RootStatus::VolumeGone
            }
            RootCheck::Unverifiable { path, error } => {
                v.verified = None;
                v.last = LastCheck::Unverifiable;
                RootStatus::Unverifiable { path, code: error.raw_os_error().unwrap_or(0) }
            }
        }
    }
}

#[uniffi::export]
impl ProjectRoot {
    /// Abre a raiz pelo caminho canônico, em bytes (links já resolvidos; um link no
    /// último componente é recusado).
    #[uniffi::constructor]
    pub fn open(path: Vec<u8>) -> Result<Arc<Self>, RootOpenFailure> {
        let handle = RootHandle::open(&path).map_err(|e| match e {
            RootOpenError::NotADirectory => RootOpenFailure::NotADirectory,
            RootOpenError::NotFound => RootOpenFailure::NotFound,
            RootOpenError::PermissionDenied => RootOpenFailure::PermissionDenied,
            RootOpenError::Other(e) => RootOpenFailure::Other { code: e.raw_os_error().unwrap_or(0) },
        })?;
        let watch = handle.watch_fd().map(|(fd, generation)| RootWatchDescriptor { fd, generation });
        let view = RootView { verified: None, last: LastCheck::Never, path: handle.path().to_vec(), watch };
        Ok(Arc::new(Self { handle: Mutex::new(handle), view: Mutex::new(view) }))
    }

    /// Conferência (na abertura, a cada aviso e periodicamente, fora da thread principal).
    pub fn check(&self) -> RootStatus {
        let mut h = self.handle();
        let c = h.check();
        self.record(&h, c)
    }

    /// Readoção pelo último caminho conhecido, sempre com a conferência.
    pub fn reacquire(&self) -> RootStatus {
        let mut h = self.handle();
        let c = h.reacquire();
        self.record(&h, c)
    }

    /// `REVOKE` do adaptador: solta os descritores, para não atrasar a ejeção.
    pub fn volume_revoked(&self) {
        let mut h = self.handle();
        h.volume_revoked();
        let mut v = self.view();
        v.verified = None;
        v.last = LastCheck::Gone;
        v.watch = None;
    }

    /// Descritor `O_EVTONLY` da raiz, emprestado ao adaptador de observação, e a geração
    /// dele (muda quando o núcleo o troca ou solta). O adaptador nunca o fecha.
    pub fn watch_descriptor(&self) -> Option<RootWatchDescriptor> {
        self.view().watch
    }

    /// Último caminho conferido (rótulo; não prova identidade). Nunca espera uma
    /// conferência em andamento.
    pub fn path(&self) -> Vec<u8> {
        self.view().path.clone()
    }

    /// Classificação de raiz ampla (D7), pela pasta conferida. `None` também quando a
    /// raiz ainda não foi conferida.
    pub fn broad_kind(&self, home: Vec<u8>) -> Option<BroadKind> {
        let v = self.view();
        let dir = v.verified.as_ref()?;
        broad::classify(&v.path, &home, dir).map(|r| match r {
            broad::BroadReason::SystemRoot => BroadKind::SystemRoot,
            broad::BroadReason::Home => BroadKind::Home,
            broad::BroadReason::VolumeRoot => BroadKind::VolumeRoot,
            broad::BroadReason::Container => BroadKind::Container,
        })
    }

    /// Resultado "volume indisponível" para um pedido que não chegou a rodar, porque a
    /// montagem terminou enquanto ele esperava vaga (P8). Não toca no volume: a pasta não
    /// fica pendente para sempre (regra A) e o erro tem estado próprio (RB6).
    pub fn unavailable_listing(&self, request: ProjectListRequest) -> Arc<ProjectListing> {
        let generation = Generation::from_raw(request.generation);
        let folder = FolderId::from_raw(request.folder);
        let e = ListError::VolumeUnavailable;
        let result = ListResult::new(generation, folder, request.seq, Err(e.clone()));
        Arc::new(ProjectListing { generation: request.generation, folder: request.folder, seq: request.seq, failure: Some((&e).into()), result: Mutex::new(Some(result)), unanswered: Mutex::new(false) })
    }

    /// Executa um pedido de listagem, numa thread de fundo de quem chama. Só a trava de
    /// leitura é usada, para copiar o descritor conferido: listagens rodam em paralelo, e
    /// nem uma chamada presa nem uma conferência presa travam as outras.
    pub fn list(&self, request: ProjectListRequest) -> Arc<ProjectListing> {
        let generation = Generation::from_raw(request.generation);
        let folder = FolderId::from_raw(request.folder);
        let failed = |kind: ListFailureKind| Arc::new(ProjectListing { generation: request.generation, folder: request.folder, seq: request.seq, failure: Some(kind), result: Mutex::new(None), unanswered: Mutex::new(true) });
        let Some(components) = pack::unnames(&request.components) else {
            return failed(ListFailureKind::Io { code: 22 });
        };
        // Sem pasta conferida: volume fora ou raiz não encontrada viram o erro
        // correspondente no modelo; sem conferência, nada é concluído (o resultado não é
        // aplicável e a pasta continua "verificando" até a raiz ser conferida e a pasta
        // marcada de novo).
        let as_error = |e: ListError| {
            let result = ListResult::new(generation, folder, request.seq, Err(e.clone()));
            Arc::new(ProjectListing { generation: request.generation, folder: request.folder, seq: request.seq, failure: Some((&e).into()), result: Mutex::new(Some(result)), unanswered: Mutex::new(false) })
        };
        let dir = {
            let v = self.view();
            match (v.verified.as_ref(), v.last) {
                (Some(d), _) => d.try_clone(),
                (None, LastCheck::Gone) => return as_error(ListError::VolumeUnavailable),
                (None, LastCheck::Missing) => return as_error(ListError::NotFound),
                (None, LastCheck::Never | LastCheck::Unverifiable | LastCheck::Found) => return failed(ListFailureKind::NotVerified),
            }
        };
        let dir = match dir {
            Ok(d) => d,
            // Por exemplo, EMFILE: erro aplicável, para a pasta não ficar "verificando".
            Err(e) => return as_error(ListError::Io(e.raw_os_error().unwrap_or(5))),
        };
        let result = ListRequest { generation, folder, seq: request.seq, components, read_rules: request.read_rules }.run(&dir);
        let failure = result.outcome.as_ref().err().map(ListFailureKind::from);
        Arc::new(ProjectListing { generation: request.generation, folder: request.folder, seq: request.seq, failure, result: Mutex::new(Some(result)), unanswered: Mutex::new(false) })
    }
}

/// Resultado de uma listagem, guardado no Rust até ser aplicado (uma vez só).
#[derive(uniffi::Object)]
pub struct ProjectListing {
    generation: u64,
    folder: u32,
    seq: u64,
    failure: Option<ListFailureKind>,
    result: Mutex<Option<ListResult>>,
    /// Sem conferência da raiz, nada é aplicável; mas o pedido voltou, e o núcleo precisa
    /// saber disso uma vez (regra A, P8), senão a pasta ficaria pendente para sempre.
    unanswered: Mutex<bool>,
}

#[uniffi::export]
impl ProjectListing {
    pub fn generation(&self) -> u64 {
        self.generation
    }
    pub fn folder(&self) -> u32 {
        self.folder
    }
    pub fn seq(&self) -> u64 {
        self.seq
    }
    pub fn failure(&self) -> Option<ListFailureKind> {
        self.failure.clone()
    }
}

// ───────────── modelo ─────────────

/// Modelo de um projeto aberto.
#[derive(uniffi::Object)]
pub struct ProjectModel {
    inner: Mutex<Project>,
    budget: Arc<ProjectBudget>,
}

impl ProjectModel {
    /// Ordem das travas: modelo, depois orçamento (o orçamento nunca trava o modelo).
    fn get(&self) -> MutexGuard<'_, Project> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

fn folder(raw: u32) -> FolderId {
    FolderId::from_raw(raw)
}

#[uniffi::export]
impl ProjectModel {
    #[uniffi::constructor]
    pub fn new(broad: bool, budget: Arc<ProjectBudget>) -> Arc<Self> {
        let project = Project::new(broad, &mut budget.get());
        Arc::new(Self { inner: Mutex::new(project), budget })
    }

    pub fn generation(&self) -> u64 {
        self.get().generation().raw()
    }
    pub fn is_broad(&self) -> bool {
        self.get().is_broad()
    }
    pub fn is_closed(&self) -> bool {
        self.get().is_closed()
    }
    pub fn is_verifying_all(&self) -> bool {
        self.get().is_verifying_all()
    }
    pub fn folder_count(&self) -> u64 {
        self.get().folder_count() as u64
    }

    pub fn expand(&self, parent: u32, name: Vec<u8>) -> Result<u32, ModelFailure> {
        let mut p = self.get();
        Ok(p.expand(folder(parent), &name, &mut self.budget.get())?.raw())
    }

    /// Recolhe. Devolve as pastas que saíram do modelo (pasta ampla).
    pub fn collapse(&self, id: u32) -> Result<Vec<u32>, ModelFailure> {
        let mut p = self.get();
        Ok(p.collapse(folder(id), &mut self.budget.get())?.into_iter().map(FolderId::raw).collect())
    }

    /// "Atualizar".
    pub fn refresh(&self, id: u32) -> Result<(), ModelFailure> {
        Ok(self.get().refresh(folder(id))?)
    }

    /// Aviso de uma pasta (adaptador kqueue).
    pub fn mark_dirty(&self, id: u32) -> bool {
        self.get().mark_dirty(folder(id))
    }

    /// Lote de caminhos de evento (adaptador FSEvents), empacotados como nomes. Devolve
    /// quantos marcaram alguma pasta; os outros são descartados sem rastro (§5.2).
    pub fn mark_dirty_paths(&self, root_path: Vec<u8>, packed_paths: Vec<u8>) -> Result<u32, ModelFailure> {
        let paths = pack::unnames(&packed_paths).ok_or(ModelFailure::Malformed)?;
        let mut p = self.get();
        Ok(paths.iter().filter(|path| p.mark_dirty_path(&root_path, path)).count() as u32)
    }

    pub fn must_scan_subdirs(&self, root_path: Vec<u8>, path: Vec<u8>) -> bool {
        self.get().must_scan_subdirs(&root_path, &path)
    }

    /// Perda de eventos ou `RootChanged`.
    pub fn signal_loss(&self) {
        self.get().signal_loss();
    }

    pub fn take_requests(&self) -> Vec<ProjectListRequest> {
        self.get()
            .take_requests()
            .into_iter()
            .map(|r| ProjectListRequest { generation: r.generation.raw(), folder: r.folder.raw(), seq: r.seq, components: pack::names(&r.components), read_rules: r.read_rules })
            .collect()
    }

    /// Aplica um lote de resultados. Um resultado já aplicado conta como descartado.
    pub fn apply(&self, listings: Vec<Arc<ProjectListing>>) -> ProjectChanges {
        let mut already = 0u64;
        let mut unanswered: Vec<(u64, u32, u64)> = Vec::new();
        let results: Vec<ListResult> = listings
            .iter()
            .filter_map(|l| {
                let r = l.result.lock().unwrap_or_else(|e| e.into_inner()).take();
                if r.is_none() {
                    already += 1;
                    let mut u = l.unanswered.lock().unwrap_or_else(|e| e.into_inner());
                    if *u {
                        *u = false;
                        unanswered.push((l.generation, l.folder, l.seq));
                    }
                }
                r
            })
            .collect();
        let mut p = self.get();
        for (generation, f, seq) in unanswered {
            p.returned_unanswered(Generation::from_raw(generation), folder(f), seq);
        }
        let mut changes: ProjectChanges = p.apply(results, &mut self.budget.get()).into();
        changes.discarded += already;
        changes
    }

    /// Pastas com observador do orçamento (adaptador kqueue, P4).
    pub fn observed_folders(&self) -> Vec<u32> {
        self.get().observed_folders().into_iter().map(FolderId::raw).collect()
    }

    /// `.gitignore` das pastas amplas com observador próprio (adaptador kqueue, ADR 0007).
    pub fn observed_rule_files(&self) -> Vec<RuleFileWatch> {
        self.get().observed_rule_files().into_iter().map(|(f, file_id)| RuleFileWatch { folder: f.raw(), file_id }).collect()
    }

    /// O adaptador não conseguiu abrir o observador do `.gitignore`: a pasta fica "não
    /// observada" e os dois descritores voltam ao orçamento.
    pub fn rule_watch_failed(&self, id: u32) -> bool {
        let mut p = self.get();
        p.rule_watch_failed(folder(id), &mut self.budget.get())
    }

    /// Entradas da última listagem com a classificação e as regras, lidas de uma vez
    /// (ADR 0007, Q5).
    pub fn classified_entries(&self, id: u32) -> Option<FolderEntries> {
        let p = self.get();
        let f = folder(id);
        let entries = p.entries(f)?;
        let classes = p.entry_classes(f)?;
        let mut rules: Vec<EntryRule> = Vec::new();
        // Uma regra por (pasta do .gitignore, linha): muitas entradas costumam ter a mesma.
        let mut index: std::collections::HashMap<(&[Vec<u8>], u32), u32> = std::collections::HashMap::new();
        let mut out = Vec::new();
        for (i, e) in entries.iter().enumerate() {
            let c = classes.get(i);
            let exclusion = c.map_or(EntryExclusion::None, |c| c.exclusion);
            let rule = match c.and_then(|c| c.rule.as_ref()) {
                None => u32::MAX,
                Some(r) => *index.entry((r.dir.as_slice(), r.line)).or_insert_with(|| {
                    rules.push(EntryRule { dir: pack::names(&r.dir), line: r.line, text: r.text.clone() });
                    (rules.len() - 1) as u32
                }),
            };
            out.push(pack::kind_code(e.kind));
            out.push(pack::exclusion_code(exclusion));
            out.extend_from_slice(&e.file_id.to_le_bytes());
            out.extend_from_slice(&rule.to_le_bytes());
            out.extend_from_slice(&(e.name.len() as u32).to_le_bytes());
            out.extend_from_slice(&e.name);
        }
        Some(FolderEntries { entries: out, rules })
    }

    /// Identificador da pasta no sistema de arquivos (0 para a raiz).
    pub fn folder_file_id(&self, id: u32) -> Option<u64> {
        self.get().folder_file_id(folder(id))
    }

    /// O adaptador não conseguiu abrir o observador: a pasta fica "não observada".
    pub fn observation_failed(&self, id: u32) -> bool {
        let mut p = self.get();
        p.observation_failed(folder(id), &mut self.budget.get())
    }

    pub fn child(&self, parent: u32, name: Vec<u8>) -> Option<u32> {
        self.get().child(folder(parent), &name).map(FolderId::raw)
    }

    /// Nomes da pasta a partir da raiz, empacotados.
    pub fn components(&self, id: u32) -> Option<Vec<u8>> {
        self.get().components(folder(id)).map(|c| pack::names(&c))
    }

    /// Entradas da última listagem, empacotadas (sem ordem de exibição: é do Swift, T2).
    pub fn entries(&self, id: u32) -> Option<Vec<u8>> {
        let p = self.get();
        p.entries(folder(id)).map(pack::entries)
    }

    pub fn status(&self, id: u32) -> FolderStatus {
        let p = self.get();
        let f = folder(id);
        let entries = p.entries(f);
        FolderStatus {
            known: p.observation(f).is_some(),
            listed: entries.is_some(),
            expanded: p.is_expanded(f),
            verifying: p.is_dirty(f),
            error: p.error(f).map(ListFailureKind::from),
            observation: p.observation(f).map(Into::into),
            entry_count: entries.map_or(0, |e| e.len() as u64),
        }
    }

    /// Encerra (T5): observadores devolvidos ao orçamento, modelo liberado, resultados
    /// atrasados descartados.
    pub fn close(&self) {
        let mut p = self.get();
        p.close(&mut self.budget.get());
    }
}

// ───────────── índice (ADR 0007, E3) ─────────────

use orka_core::project::index::{IndexIncomplete, IndexState, IndexUnavailable, ProjectIndex};

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum IndexStateKind {
    Building,
    Available,
    Incomplete,
    Unavailable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum IndexIncompleteKind {
    EntryLimit,
    UnreadFolders,
    RuleFile,
    UnknownCaseSensitivity,
    VolumeNotResponding,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum IndexUnavailableKind {
    BroadRoot,
    RootUnavailable,
    Closed,
}

/// Situação do índice (Q11), calculada no núcleo.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct IndexStatusData {
    pub state: IndexStateKind,
    pub incomplete: Vec<IndexIncompleteKind>,
    pub unavailable: Option<IndexUnavailableKind>,
    /// Entradas mantidas: pastas, arquivos e links (limite da Q7).
    pub entries: u64,
    /// Arquivos e links.
    pub files: u64,
    pub unread_folders: u64,
    pub pending_folders: u64,
    pub other_volume_folders: u64,
    /// Memória aproximada do índice (medição da E3).
    pub approximate_bytes: u64,
}

/// Índice de caminhos de um projeto comum (ADR 0007, E3). Uma operação por vez: o
/// adaptador pede [`ProjectPathIndex::next_request`], executa a listagem pela raiz
/// conferida (`ProjectRoot::list`) numa vaga de índice e devolve o resultado.
#[derive(uniffi::Object)]
pub struct ProjectPathIndex {
    inner: Mutex<ProjectIndex>,
    /// Última consulta pedida (fora da trava): uma consulta mais antiga em andamento se
    /// abandona sozinha (ADR 0007, Q8: cada tecla cancela a anterior).
    latest_query: std::sync::atomic::AtomicU64,
}

/// Resultado de uma consulta da abertura rápida (ADR 0007, Q8).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct IndexQueryResult {
    /// Total de arquivos e links que casam.
    pub total: u64,
    /// Caminhos relativos à raiz, empacotados como nomes, na ordem de exibição.
    pub paths: Vec<u8>,
    /// Abandonada: uma consulta mais nova chegou.
    pub cancelled: bool,
}

impl ProjectPathIndex {
    fn get(&self) -> MutexGuard<'_, ProjectIndex> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[uniffi::export]
impl ProjectPathIndex {
    #[uniffi::constructor]
    pub fn new(broad: bool) -> Arc<Self> {
        Arc::new(Self { inner: Mutex::new(ProjectIndex::new(broad)), latest_query: Default::default() })
    }

    /// Com outro limite de entradas (testes).
    #[uniffi::constructor]
    pub fn with_limit(broad: bool, limit: u64) -> Arc<Self> {
        Arc::new(Self { inner: Mutex::new(ProjectIndex::with_limit(broad, limit as usize)), latest_query: Default::default() })
    }

    pub fn next_request(&self) -> Option<ProjectListRequest> {
        self.get().next_request().map(|r| ProjectListRequest { generation: r.generation.raw(), folder: r.folder.raw(), seq: r.seq, components: pack::names(&r.components), read_rules: r.read_rules })
    }

    /// Aplica o resultado da listagem pedida. Devolve se foi aplicado.
    pub fn apply(&self, listing: Arc<ProjectListing>) -> bool {
        let r = listing.result.lock().unwrap_or_else(|e| e.into_inner()).take();
        let mut idx = self.get();
        match r {
            Some(r) => idx.apply(r),
            None => {
                let mut u = listing.unanswered.lock().unwrap_or_else(|e| e.into_inner());
                if *u {
                    *u = false;
                    idx.returned_unanswered(Generation::from_raw(listing.generation), folder(listing.folder), listing.seq);
                }
                false
            }
        }
    }

    /// Caminhos de evento (Q6), empacotados como nomes. Devolve quantos marcaram uma pasta
    /// indexada; os outros são descartados sem rastro.
    pub fn mark_dirty_paths(&self, root_path: Vec<u8>, packed_paths: Vec<u8>) -> Result<u32, ModelFailure> {
        let paths = pack::unnames(&packed_paths).ok_or(ModelFailure::Malformed)?;
        let mut idx = self.get();
        Ok(paths.iter().filter(|p| idx.mark_dirty_path(&root_path, p)).count() as u32)
    }

    pub fn must_scan_subdirs(&self, root_path: Vec<u8>, path: Vec<u8>) -> bool {
        self.get().must_scan_subdirs(&root_path, &path)
    }

    pub fn signal_loss(&self) {
        self.get().signal_loss();
    }

    /// Raiz perdida ou volume fora (conferência da raiz).
    pub fn set_root_unavailable(&self, unavailable: bool) {
        self.get().set_root_unavailable(unavailable);
    }

    /// Leitura presa há mais de 5 s (seção 7.2).
    pub fn set_suspended(&self, suspended: bool) {
        self.get().set_suspended(suspended);
    }

    /// "Tentar de novo" (Q11).
    pub fn retry(&self) {
        self.get().retry();
    }

    pub fn in_flight(&self) -> bool {
        self.get().in_flight()
    }

    pub fn status(&self) -> IndexStatusData {
        let idx = self.get();
        let s = idx.status();
        IndexStatusData {
            state: match s.state {
                IndexState::Building => IndexStateKind::Building,
                IndexState::Available => IndexStateKind::Available,
                IndexState::Incomplete => IndexStateKind::Incomplete,
                IndexState::Unavailable => IndexStateKind::Unavailable,
            },
            incomplete: s
                .incomplete
                .iter()
                .map(|r| match r {
                    IndexIncomplete::EntryLimit => IndexIncompleteKind::EntryLimit,
                    IndexIncomplete::UnreadFolders => IndexIncompleteKind::UnreadFolders,
                    IndexIncomplete::RuleFile => IndexIncompleteKind::RuleFile,
                    IndexIncomplete::UnknownCaseSensitivity => IndexIncompleteKind::UnknownCaseSensitivity,
                    IndexIncomplete::VolumeNotResponding => IndexIncompleteKind::VolumeNotResponding,
                })
                .collect(),
            unavailable: s.unavailable.map(|u| match u {
                IndexUnavailable::BroadRoot => IndexUnavailableKind::BroadRoot,
                IndexUnavailable::RootUnavailable => IndexUnavailableKind::RootUnavailable,
                IndexUnavailable::Closed => IndexUnavailableKind::Closed,
            }),
            entries: s.entries as u64,
            files: s.files as u64,
            unread_folders: s.unread_folders as u64,
            pending_folders: s.pending_folders as u64,
            other_volume_folders: s.other_volume_folders as u64,
            approximate_bytes: idx.approximate_bytes() as u64,
        }
    }

    /// Caminhos mantidos, relativos à raiz, empacotados como nomes (testes; a consulta da
    /// abertura rápida é da E4).
    pub fn entry_paths(&self) -> Vec<u8> {
        let e = self.get().entries();
        pack::names(e.iter().map(|(p, _)| p))
    }

    /// Encerra (T5).
    pub fn close(&self) {
        self.get().close();
    }

    /// Começa uma consulta: devolve o número dela. Uma consulta com número mais antigo,
    /// ainda em andamento, é abandonada. Não espera a trava.
    pub fn begin_query(&self) -> u64 {
        self.latest_query.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1
    }

    /// Consulta por nome (fora da thread principal). `forms`: a consulta em NFC e em NFD,
    /// em UTF-8. Só arquivos e links; no máximo `limit` resultados.
    pub fn query(&self, ticket: u64, forms: Vec<Vec<u8>>, limit: u32) -> IndexQueryResult {
        let stale = || self.latest_query.load(std::sync::atomic::Ordering::SeqCst) != ticket;
        if stale() {
            return IndexQueryResult { total: 0, paths: Vec::new(), cancelled: true };
        }
        let refs: Vec<&[u8]> = forms.iter().map(Vec::as_slice).collect();
        let r = self.get().query(&refs, limit as usize, &stale);
        IndexQueryResult { total: r.total as u64, paths: pack::names(&r.paths), cancelled: r.cancelled }
    }
}

/// Ordena uma lista pequena de caminhos (documentos abertos) com a mesma correspondência
/// da abertura rápida (ADR 0007, Q8). `paths`: caminhos empacotados como nomes;
/// `name_starts`: onde começa o nome em cada um (bytes). Devolve os índices dos que casam,
/// do melhor para o pior.
#[uniffi::export]
pub fn quick_open_rank(forms: Vec<Vec<u8>>, paths: Vec<u8>, name_starts: Vec<u32>) -> Vec<u32> {
    let Some(list) = pack::unnames(&paths) else { return Vec::new() };
    let refs: Vec<&[u8]> = forms.iter().map(Vec::as_slice).collect();
    let query = orka_core::project::quick_open::Query::new(&refs);
    if query.is_empty() {
        return Vec::new();
    }
    let path_refs: Vec<&[u8]> = list.iter().map(Vec::as_slice).collect();
    let starts: Vec<usize> = name_starts.iter().map(|&s| s as usize).collect();
    orka_core::project::quick_open::rank_paths(&query, &path_refs, &starts).into_iter().map(|(_, i)| i as u32).collect()
}
