//! Fronteira Rust/Swift do Puga (ADR 0002), bloco 1.
//!
//! Só converte tipos entre `orka-core` e o Swift; nenhuma regra de negócio mora aqui.
//! - APIs de grão grosso: abrir, informações, conteúdo, salvar.
//! - Conteúdo atravessa empacotado em bytes (`Vec<u8>` → `Data`), nunca item a item.
//! - Erros atravessam como enums tipados (`throws` no Swift); nenhum pânico atravessa.
//! - Não há `unsafe` neste arquivo.

use std::path::Path;

use orka_core::syntax::{HighlightMode, Highlighter, SyntaxLanguage, SyntaxRequest, SyntaxResult};
use std::sync::{Arc, Mutex, MutexGuard};

use orka_core::{
    DiskStatus, Document, DocumentInfo, Indentation, Durability, EditError, EditResult, Encoding, LineEndings, LineSlice, OpenError, PositionError, RecoveryError,
    RecoverySnapshot, ReplaceError, Rounding, SaveError, SaveReport, SaveStage, SearchError, SearchQuery, SearchSnapshot, Selection, Viewport, ViewportError,
};

uniffi::setup_scaffolding!();

/// Bloco 8, P2: projeto (ADR 0006).
pub mod project;

// ───────────── tipos da fronteira ─────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TextEncoding {
    Utf8,
    Utf8WithBom,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum LineEndingKind {
    None,
    Lf,
    Crlf,
    Mixed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DurabilityLevel {
    Complete,
    Reduced,
    NoGuarantee,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SaveStep {
    Verify,
    CreateTemp,
    Write,
    Metadata,
    Sync,
    Rename,
}

/// Informações de um documento (registro pequeno, uma chamada).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DocumentSummary {
    pub name: String,
    pub path: String,
    pub size_bytes: u64,
    pub lines: u64,
    pub encoding: TextEncoding,
    pub line_endings: LineEndingKind,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SaveOutcome {
    pub durability: DurabilityLevel,
    pub note: Option<String>,
}

/// Linhas visíveis (bloco 2, ADR 0002): texto UTF-8 concatenado em bytes e os
/// metadados num vetor de primitivos, `LINE_FIELDS` valores por linha, nunca um
/// registro por linha: `[início no texto, bytes entregues, bytes totais, UTF-16 total,
/// truncada (0 ou 1), byte inicial da linha no documento]`. A linha `i` do vetor é a linha `first_line + i`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ViewportData {
    pub first_line: u64,
    pub total_lines: u64,
    pub text: Vec<u8>,
    pub lines: Vec<u64>,
}

/// Número de valores por linha em `ViewportData::lines`.
pub const LINE_FIELDS: usize = 6;

/// `LINE_FIELDS` para o Swift (constantes não atravessam o UniFFI).
#[uniffi::export]
pub fn viewport_line_fields() -> u32 {
    LINE_FIELDS as u32
}

/// Trecho de uma linha longa.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LineSliceData {
    pub line: u64,
    pub start: u64,
    pub text: Vec<u8>,
    pub truncated: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum ViewportFailure {
    LineOutOfRange { line: u64, total: u64 },
    BadOffset { line: u64, offset: u64 },
}

impl std::fmt::Display for ViewportFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for ViewportFailure {}

impl From<ViewportError> for ViewportFailure {
    fn from(e: ViewportError) -> Self {
        match e {
            ViewportError::LineOutOfRange { line, total } => Self::LineOutOfRange { line, total },
            ViewportError::BadOffset { line, offset } => Self::BadOffset { line, offset },
        }
    }
}

impl From<Viewport> for ViewportData {
    fn from(v: Viewport) -> Self {
        let mut lines = Vec::with_capacity(v.lines.len() * LINE_FIELDS);
        for l in &v.lines {
            lines.extend_from_slice(&[l.text_start as u64, l.text_len as u64, l.byte_len, l.utf16_len, l.truncated as u64, l.start_byte]);
        }
        Self { first_line: v.first_line, total_lines: v.total_lines, text: v.text, lines }
    }
}

impl From<LineSlice> for LineSliceData {
    fn from(s: LineSlice) -> Self {
        Self { line: s.line, start: s.start, text: s.text, truncated: s.truncated }
    }
}

// ───────────── edição (bloco 3, E2) ─────────────

/// Seleção: âncora e cabeça (a âncora pode vir depois da cabeça).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct SelectionData {
    pub anchor: u64,
    pub head: u64,
}

/// O que uma alteração mudou (offsets em bytes do texto, sem o BOM).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EditOutcome {
    pub revision: u64,
    pub start: u64,
    pub removed_len: u64,
    pub inserted_len: u64,
    pub first_line: u64,
    pub removed_line_breaks: u64,
    pub inserted_line_breaks: u64,
}

/// Índice UTF-16 no meio de um par de surrogates.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RoundingMode {
    Down,
    Up,
    Strict,
}

/// Falha de edição ou de posição. Nenhuma operação que falha altera o documento.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum EditFailure {
    OutOfBounds { offset: u64, len: u64 },
    NotCharBoundary { offset: u64 },
    InvalidRange { start: u64, end: u64 },
    InsideSurrogatePair { index: u64 },
}

impl std::fmt::Display for EditFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for EditFailure {}

impl From<EditError> for EditFailure {
    fn from(e: EditError) -> Self {
        match e {
            EditError::OutOfBounds { offset, len } => Self::OutOfBounds { offset, len },
            EditError::NotCharBoundary { offset } => Self::NotCharBoundary { offset },
            EditError::InvalidRange { start, end } => Self::InvalidRange { start, end },
        }
    }
}

impl From<PositionError> for EditFailure {
    fn from(e: PositionError) -> Self {
        match e {
            PositionError::OutOfBounds { index, len } => Self::OutOfBounds { offset: index, len },
            PositionError::InsideSurrogatePair { index } => Self::InsideSurrogatePair { index },
        }
    }
}

impl From<RoundingMode> for Rounding {
    fn from(r: RoundingMode) -> Self {
        match r {
            RoundingMode::Down => Rounding::Down,
            RoundingMode::Up => Rounding::Up,
            RoundingMode::Strict => Rounding::Strict,
        }
    }
}

impl From<Selection> for SelectionData {
    fn from(s: Selection) -> Self {
        Self { anchor: s.anchor, head: s.head }
    }
}

impl From<EditResult> for EditOutcome {
    fn from(r: EditResult) -> Self {
        Self {
            revision: r.revision,
            start: r.start,
            removed_len: r.removed_len,
            inserted_len: r.inserted_len,
            first_line: r.first_line,
            removed_line_breaks: r.removed_line_breaks,
            inserted_line_breaks: r.inserted_line_breaks,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum OpenFailure {
    NotFound,
    PermissionDenied,
    IsDirectory,
    NotRegularFile,
    InvalidUtf8 { offset: u64 },
    UnsupportedEncoding { encoding: String },
    Io { message: String },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum SaveFailure {
    /// Documento novo, ainda sem arquivo: só "Salvar como…".
    Untitled,
    ExternallyModified { reason: String },
    PermissionDenied { step: SaveStep },
    Io { step: SaveStep, message: String },
}

impl std::fmt::Display for OpenFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for OpenFailure {}

impl std::fmt::Display for SaveFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for SaveFailure {}

// ───────────── conversões (sem lógica) ─────────────

impl From<OpenError> for OpenFailure {
    fn from(e: OpenError) -> Self {
        match e {
            OpenError::NotFound => Self::NotFound,
            OpenError::PermissionDenied => Self::PermissionDenied,
            OpenError::IsDirectory => Self::IsDirectory,
            OpenError::NotRegularFile => Self::NotRegularFile,
            OpenError::InvalidUtf8 { offset } => Self::InvalidUtf8 { offset },
            OpenError::UnsupportedEncoding { encoding } => Self::UnsupportedEncoding { encoding },
            OpenError::Io { message } => Self::Io { message },
        }
    }
}

impl From<SaveStage> for SaveStep {
    fn from(s: SaveStage) -> Self {
        match s {
            SaveStage::Verify => Self::Verify,
            SaveStage::CreateTemp => Self::CreateTemp,
            SaveStage::Write => Self::Write,
            SaveStage::Metadata => Self::Metadata,
            SaveStage::Sync => Self::Sync,
            SaveStage::Rename => Self::Rename,
        }
    }
}

impl From<SaveError> for SaveFailure {
    fn from(e: SaveError) -> Self {
        match e {
            SaveError::Untitled => Self::Untitled,
            SaveError::ExternallyModified { reason } => Self::ExternallyModified { reason },
            SaveError::PermissionDenied { stage } => Self::PermissionDenied { step: stage.into() },
            SaveError::Io { stage, message } => Self::Io { step: stage.into(), message },
        }
    }
}

impl From<SaveReport> for SaveOutcome {
    fn from(r: SaveReport) -> Self {
        let durability = match r.durability {
            Durability::Complete => DurabilityLevel::Complete,
            Durability::Reduced => DurabilityLevel::Reduced,
            Durability::NoGuarantee => DurabilityLevel::NoGuarantee,
        };
        Self { durability, note: r.note }
    }
}

impl From<DocumentInfo> for DocumentSummary {
    fn from(i: DocumentInfo) -> Self {
        Self {
            name: i.name,
            path: i.path.to_string_lossy().into_owned(),
            size_bytes: i.size_bytes,
            lines: i.lines,
            encoding: match i.encoding {
                Encoding::Utf8 => TextEncoding::Utf8,
                Encoding::Utf8WithBom => TextEncoding::Utf8WithBom,
            },
            line_endings: match i.line_endings {
                LineEndings::None => LineEndingKind::None,
                LineEndings::Lf => LineEndingKind::Lf,
                LineEndings::Crlf => LineEndingKind::Crlf,
                LineEndings::Mixed => LineEndingKind::Mixed,
            },
        }
    }
}

// ───────────── recuperação e alteração externa (bloco 4, D2) ─────────────

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum RecoveryFailure {
    Unsafe { reason: String },
    Corrupt { reason: String },
    NoSpace,
    Io { message: String },
}

impl std::fmt::Display for RecoveryFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for RecoveryFailure {}

impl From<RecoveryError> for RecoveryFailure {
    fn from(e: RecoveryError) -> Self {
        match e {
            RecoveryError::Unsafe { reason } => Self::Unsafe { reason },
            RecoveryError::Corrupt { reason } => Self::Corrupt { reason },
            RecoveryError::NoSpace => Self::NoSpace,
            RecoveryError::Io { message } => Self::Io { message },
        }
    }
}

/// Situação do arquivo em disco.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum DiskCheck {
    Unchanged,
    Modified { reason: String },
    Missing,
    Unreadable { message: String },
}

impl From<DiskStatus> for DiskCheck {
    fn from(s: DiskStatus) -> Self {
        match s {
            DiskStatus::Unchanged => Self::Unchanged,
            DiskStatus::Modified { reason } => Self::Modified { reason },
            DiskStatus::Missing => Self::Missing,
            DiskStatus::Unreadable { message } => Self::Unreadable { message },
        }
    }
}

/// Cópia instantânea de um documento para a recuperação. Imutável: pode ser gravada
/// em outra thread enquanto o documento continua sendo editado.
#[derive(uniffi::Object)]
pub struct RecoveryCopy {
    inner: RecoverySnapshot,
}

#[uniffi::export]
impl RecoveryCopy {
    /// Grava a cópia em `dir` com o nome do documento `id` (gravação atômica).
    pub fn write(&self, dir: String, id: String, label: String) -> Result<(), RecoveryFailure> {
        self.inner.write(Path::new(&dir), &id, &label)?;
        Ok(())
    }
}

/// Documento lido de uma cópia de recuperação.
#[derive(uniffi::Record)]
pub struct RecoveredFile {
    pub document: Arc<CoreDocument>,
    pub id: String,
    pub label: String,
    pub untitled: bool,
    pub path: String,
    pub created_unix_ms: u64,
    pub original_changed: bool,
}

/// Lê e valida uma cópia de recuperação.
#[uniffi::export]
pub fn read_recovery_file(path: String) -> Result<RecoveredFile, RecoveryFailure> {
    let r = orka_core::read_recovery(Path::new(&path))?;
    Ok(RecoveredFile {
        document: Arc::new(CoreDocument { inner: Mutex::new(r.document) }),
        id: r.id,
        label: r.label,
        untitled: r.untitled,
        path: r.target.to_string_lossy().into_owned(),
        created_unix_ms: r.created_ms,
        original_changed: r.original_changed,
    })
}

/// Cria e confere a pasta de recuperação (dono, 0700, sem link simbólico).
#[uniffi::export]
pub fn prepare_recovery_directory(dir: String) -> Result<(), RecoveryFailure> {
    Ok(orka_core::prepare_recovery_dir(Path::new(&dir))?)
}

/// Nome de um temporário de gravação interrompida (removível).
#[uniffi::export]
pub fn is_recovery_temp_name(name: String) -> bool {
    orka_core::is_recovery_temp(&name)
}

/// Extensão das cópias de recuperação.
#[uniffi::export]
pub fn recovery_file_extension() -> String {
    orka_core::RECOVERY_EXTENSION.to_string()
}

// ───────────── busca e substituição (bloco 4, D3) ─────────────

/// O que procurar (busca literal).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchQueryData {
    pub needle: String,
    pub case_sensitive: bool,
    pub whole_word: bool,
}

impl From<SearchQueryData> for SearchQuery {
    fn from(q: SearchQueryData) -> Self {
        SearchQuery { needle: q.needle, case_sensitive: q.case_sensitive, whole_word: q.whole_word }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum SearchFailure {
    Cancelled,
    EmptyQuery,
}

impl std::fmt::Display for SearchFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for SearchFailure {}

impl From<SearchError> for SearchFailure {
    fn from(e: SearchError) -> Self {
        match e {
            SearchError::Cancelled => Self::Cancelled,
            SearchError::EmptyQuery => Self::EmptyQuery,
        }
    }
}

/// Ocorrências: `ranges` empacotado em bytes (ADR 0002), pares `[início, fim, …]` de
/// u64 little-endian (offsets de byte do texto). Um milhão de ocorrências atravessa
/// como um único bloco, não como dois milhões de valores.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchResultsData {
    pub revision: u64,
    pub total: u64,
    pub ranges: Vec<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ByteRange {
    pub start: u64,
    pub end: u64,
}

/// Cópia instantânea do texto para busca em outra thread.
#[derive(uniffi::Object)]
pub struct SearchCopy {
    inner: SearchSnapshot,
}

#[uniffi::export]
impl SearchCopy {
    pub fn revision(&self) -> u64 {
        self.inner.revision()
    }

    /// Cancela as buscas em andamento nesta cópia.
    pub fn cancel(&self) {
        self.inner.cancel();
    }

    pub fn find_all(&self, query: SearchQueryData, limit: u64) -> Result<SearchResultsData, SearchFailure> {
        let r = self.inner.find_all(&query.into(), limit as usize)?;
        let mut packed = Vec::with_capacity(r.ranges.len() * 16);
        for x in &r.ranges {
            packed.extend_from_slice(&x.start.to_le_bytes());
            packed.extend_from_slice(&x.end.to_le_bytes());
        }
        Ok(SearchResultsData { revision: r.revision, total: r.total, ranges: packed })
    }

    pub fn find_next(&self, query: SearchQueryData, from: u64, backwards: bool, wrap: bool) -> Result<Option<ByteRange>, SearchFailure> {
        Ok(self.inner.find_next(&query.into(), from, backwards, wrap)?.map(|r| ByteRange { start: r.start, end: r.end }))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum ReplaceFailure {
    StaleRevision { expected: u64, actual: u64 },
    Unordered,
    Edit { failure: EditFailure },
}

impl std::fmt::Display for ReplaceFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for ReplaceFailure {}

impl From<ReplaceError> for ReplaceFailure {
    fn from(e: ReplaceError) -> Self {
        match e {
            ReplaceError::StaleRevision { expected, actual } => Self::StaleRevision { expected, actual },
            ReplaceError::Unordered => Self::Unordered,
            ReplaceError::Edit(e) => Self::Edit { failure: e.into() },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReplaceOutcome {
    pub count: u64,
    pub revision: u64,
    pub first_line: u64,
    /// A mudança como um único trecho (ausente se nada foi trocado).
    pub edit: Option<EditOutcome>,
}

// ───────────── indentação (bloco 4, D4) ─────────────

/// Estilo de indentação: um tab, ou `width` espaços por nível.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct IndentationData {
    pub use_tabs: bool,
    pub width: u8,
}

impl From<Indentation> for IndentationData {
    fn from(i: Indentation) -> Self {
        Self { use_tabs: i.use_tabs, width: i.width }
    }
}

impl From<IndentationData> for Indentation {
    fn from(i: IndentationData) -> Self {
        Indentation { use_tabs: i.use_tabs, width: i.width }
    }
}

/// Linhas abrangidas pela seleção.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct LineSpan {
    pub first: u64,
    pub last: u64,
}

// ───────────── objeto exportado ─────────────

/// Documento aberto. O UniFFI compartilha objetos por `Arc` com métodos `&self`,
/// por isso o `Mutex` (na prática, só a thread principal o usa).
#[derive(uniffi::Object)]
pub struct CoreDocument {
    inner: Mutex<Document>,
}

impl CoreDocument {
    /// Um `Mutex` envenenado não pode derrubar o app pela fronteira: o documento
    /// continua consistente porque toda alteração do núcleo é atômica ou desfeita.
    fn doc(&self) -> MutexGuard<'_, Document> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[uniffi::export]
impl CoreDocument {
    /// Abre o arquivo sem modificá-lo.
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Arc<Self>, OpenFailure> {
        let doc = Document::open(Path::new(&path))?;
        Ok(Arc::new(Self { inner: Mutex::new(doc) }))
    }

    /// Documento novo e vazio, sem arquivo (bloco 4, D1).
    #[uniffi::constructor]
    pub fn new_untitled() -> Arc<Self> {
        Arc::new(Self { inner: Mutex::new(Document::new_untitled()) })
    }

    /// Ainda sem arquivo (só "Salvar como…")?
    pub fn is_untitled(&self) -> bool {
        self.doc().is_untitled()
    }

    pub fn summary(&self) -> DocumentSummary {
        self.doc().info().into()
    }

    /// Conteúdo exato do arquivo (BOM incluído), empacotado em bytes.
    pub fn contents(&self) -> Vec<u8> {
        self.doc().bytes()
    }

    /// Salva no arquivo de origem.
    pub fn save(&self) -> Result<SaveOutcome, SaveFailure> {
        Ok(self.doc().save()?.into())
    }

    /// "Salvar como…": grava em `path` e passa a editar esse arquivo.
    pub fn save_as(&self, path: String) -> Result<SaveOutcome, SaveFailure> {
        Ok(self.doc().save_as(std::path::Path::new(&path))?.into())
    }

    /// Cópia instantânea para a recuperação após falha (D2): barata; gravar é caro e
    /// pode rodar em outra thread.
    pub fn recovery_copy(&self) -> Arc<RecoveryCopy> {
        Arc::new(RecoveryCopy { inner: self.doc().recovery_snapshot() })
    }

    /// Cópia instantânea para busca (D3): barata; buscar pode rodar em outra thread.
    pub fn search_copy(&self) -> Arc<SearchCopy> {
        Arc::new(SearchCopy { inner: self.doc().search_snapshot() })
    }

    /// Substitui os intervalos `ranges` (empacotados como em `SearchResultsData`, da
    /// busca na revisão `expected_revision`) por `text`, numa única unidade de desfazer.
    pub fn replace_ranges(&self, ranges: Vec<u8>, text: String, expected_revision: u64) -> Result<ReplaceOutcome, ReplaceFailure> {
        if !ranges.len().is_multiple_of(16) {
            return Err(ReplaceFailure::Unordered);
        }
        let word = |b: &[u8]| u64::from_le_bytes(b.try_into().unwrap_or([0; 8]));
        let rs: Vec<std::ops::Range<u64>> = ranges.chunks(16).map(|p| word(&p[..8])..word(&p[8..])).collect();
        let r = self.doc().replace_ranges(&rs, &text, expected_revision)?;
        Ok(ReplaceOutcome { count: r.count, revision: r.revision, first_line: r.first_line, edit: r.edit.map(Into::into) })
    }

    /// Estilo de indentação do arquivo (amostra das primeiras linhas).
    pub fn detect_indentation(&self) -> IndentationData {
        self.doc().detect_indentation().into()
    }

    /// Linhas abrangidas pela seleção.
    pub fn selected_lines(&self) -> LineSpan {
        let (first, last) = self.doc().selected_lines();
        LineSpan { first, last }
    }

    /// Indenta (ou desindenta) as linhas `first..=last`, numa unidade de desfazer;
    /// devolve as alterações (vazio: nada mudou).
    pub fn indent_lines(&self, first: u64, last: u64, outdent: bool, style: IndentationData) -> Vec<EditOutcome> {
        self.doc().indent_lines(first, last, outdent, style.into()).into_iter().map(Into::into).collect()
    }

    /// Enter com indentação automática (chaves), numa unidade de desfazer.
    pub fn insert_newline(&self, newline: String) -> Result<EditOutcome, EditFailure> {
        Ok(self.doc().insert_newline(&newline)?.into())
    }

    /// Digitar `}`, `]` ou `)` numa linha só com indentação: tira um nível (ou nada).
    pub fn type_closer(&self, ch: String) -> Option<EditOutcome> {
        let mut chars = ch.chars();
        match (chars.next(), chars.next()) {
            (Some(c), None) => self.doc().type_closer(c).map(Into::into),
            _ => None,
        }
    }

    /// Move as linhas da seleção uma linha para cima ou para baixo (bloco 5).
    pub fn move_lines(&self, up: bool) -> Option<EditOutcome> {
        self.doc().move_lines(up).map(Into::into)
    }

    /// Duplica as linhas da seleção logo abaixo; a seleção vai para a cópia.
    pub fn duplicate_lines(&self) -> Option<EditOutcome> {
        self.doc().duplicate_lines().map(Into::into)
    }

    /// Apaga as linhas da seleção, com o terminador.
    pub fn delete_lines(&self) -> Option<EditOutcome> {
        self.doc().delete_lines().map(Into::into)
    }

    /// Indentação do início da linha até o cursor (o Enter a repete).
    pub fn leading_indentation(&self) -> String {
        self.doc().leading_indentation()
    }

    /// O arquivo em disco mudou fora do Puga? Só lê.
    pub fn disk_status(&self) -> DiskCheck {
        self.doc().disk_status().into()
    }

    /// "Manter minha versão": a versão atual do disco passa a ser a conhecida; o texto
    /// do editor não muda e continua não salvo. Nada é gravado.
    pub fn adopt_disk_version(&self) -> Result<(), OpenFailure> {
        Ok(self.doc().adopt_disk_version()?)
    }

    /// Total de linhas exibidas (quebras + 1).
    pub fn display_line_count(&self) -> u64 {
        self.doc().display_line_count()
    }

    /// Linhas `first..first+count`, uma chamada por quadro (RENDERING.md §2).
    pub fn viewport(&self, first: u64, count: u32, max_bytes_per_line: u32) -> Result<ViewportData, ViewportFailure> {
        Ok(self.doc().viewport(first, count, max_bytes_per_line)?.into())
    }

    /// Tamanho do documento em unidades UTF-16 (acessibilidade).
    pub fn utf16_length(&self) -> u64 {
        self.doc().utf16_len()
    }

    /// Índice UTF-16 do início da linha (acessibilidade).
    pub fn line_utf16_start(&self, line: u64) -> Result<u64, ViewportFailure> {
        Ok(self.doc().line_utf16_start(line)?)
    }

    /// Linha que contém o índice UTF-16 (acessibilidade); nunca falha.
    pub fn line_of_utf16(&self, index: u64) -> u64 {
        self.doc().line_of_utf16(index)
    }

    // ───── edição (bloco 3, E2): uma chamada por ação, sem lógica aqui ─────

    /// Substitui os bytes `start..end` por `text`.
    pub fn edit(&self, start: u64, end: u64, text: String) -> Result<EditOutcome, EditFailure> {
        Ok(self.doc().edit(start..end, &text)?.into())
    }

    /// Substitui o intervalo UTF-16 `start..end` por `text`. Índices no meio de um par
    /// de surrogates são recusados; nada muda.
    pub fn edit_utf16(&self, start: u64, end: u64, text: String) -> Result<EditOutcome, EditFailure> {
        let mut doc = self.doc();
        if start > end {
            return Err(EditFailure::InvalidRange { start, end });
        }
        let s = doc.byte_of_utf16(start, Rounding::Strict)?;
        let e = doc.byte_of_utf16(end, Rounding::Strict)?;
        Ok(doc.edit(s..e, &text)?.into())
    }

    /// Substitui a seleção por `text` (digitar, colar, apagar a seleção com "").
    pub fn replace_selection(&self, text: String) -> Result<EditOutcome, EditFailure> {
        Ok(self.doc().replace_selection(&text)?.into())
    }

    pub fn selection(&self) -> SelectionData {
        self.doc().selection().into()
    }

    /// Seleção em índices UTF-16.
    pub fn selection_utf16(&self) -> SelectionData {
        let doc = self.doc();
        let s = doc.selection();
        SelectionData { anchor: doc.utf16_of_byte(s.anchor), head: doc.utf16_of_byte(s.head) }
    }

    pub fn set_selection(&self, anchor: u64, head: u64) -> Result<(), EditFailure> {
        Ok(self.doc().set_selection(anchor, head)?)
    }

    /// Define a seleção em índices UTF-16, com o arredondamento escolhido para
    /// índices no meio de um par de surrogates.
    pub fn set_selection_utf16(&self, anchor: u64, head: u64, rounding: RoundingMode) -> Result<(), EditFailure> {
        let mut doc = self.doc();
        let a = doc.byte_of_utf16(anchor, rounding.into())?;
        let h = doc.byte_of_utf16(head, rounding.into())?;
        Ok(doc.set_selection(a, h)?)
    }

    pub fn begin_undo_group(&self) {
        self.doc().begin_undo_group();
    }

    pub fn end_undo_group(&self) {
        self.doc().end_undo_group();
    }

    /// Desfaz a última unidade; `None` se não houver o que desfazer.
    pub fn undo(&self) -> Option<Vec<EditOutcome>> {
        self.doc().undo().map(|v| v.into_iter().map(Into::into).collect())
    }

    /// Refaz a última unidade desfeita; `None` se não houver.
    pub fn redo(&self) -> Option<Vec<EditOutcome>> {
        self.doc().redo().map(|v| v.into_iter().map(Into::into).collect())
    }

    pub fn can_undo(&self) -> bool {
        self.doc().can_undo()
    }

    pub fn can_redo(&self) -> bool {
        self.doc().can_redo()
    }

    pub fn is_modified(&self) -> bool {
        self.doc().is_modified()
    }

    pub fn revision(&self) -> u64 {
        self.doc().revision()
    }

    /// Offset de byte de um índice UTF-16.
    pub fn byte_of_utf16(&self, index: u64, rounding: RoundingMode) -> Result<u64, EditFailure> {
        Ok(self.doc().byte_of_utf16(index, rounding.into())?)
    }

    /// Índice UTF-16 de um offset de byte (arredonda para o início do caractere).
    pub fn utf16_of_byte(&self, byte: u64) -> u64 {
        self.doc().utf16_of_byte(byte)
    }

    /// Trecho de uma linha longa a partir de `start` (limite de caractere).
    pub fn line_slice(&self, line: u64, start: u64, max_bytes: u32) -> Result<LineSliceData, ViewportFailure> {
        Ok(self.doc().line_slice(line, start, max_bytes)?.into())
    }
}

// ───────────── só para os testes da fronteira ─────────────

// ───────────── destaque de sintaxe (bloco 6, ADR 0004) ─────────────

/// Modo de destaque (a renderização avisa quando está degradado).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum HighlightModeKind {
    Complete,
    WindowTooLarge,
    WindowSlow,
    OffTooLarge,
    OffUnrecognized,
}

impl From<HighlightMode> for HighlightModeKind {
    fn from(m: HighlightMode) -> Self {
        match m {
            HighlightMode::Complete => HighlightModeKind::Complete,
            HighlightMode::WindowTooLarge => HighlightModeKind::WindowTooLarge,
            HighlightMode::WindowSlow => HighlightModeKind::WindowSlow,
            HighlightMode::OffTooLarge => HighlightModeKind::OffTooLarge,
            HighlightMode::OffUnrecognized => HighlightModeKind::OffUnrecognized,
        }
    }
}

/// Pedido de destaque: cópia instantânea do texto e edições, sem tocar no documento.
#[derive(uniffi::Object)]
pub struct SyntaxJob {
    inner: SyntaxRequest,
}

#[uniffi::export]
impl SyntaxJob {
    pub fn revision(&self) -> u64 {
        self.inner.revision()
    }
}

/// Resultado de um pedido, devolvido ao documento na thread principal.
#[derive(uniffi::Object)]
pub struct SyntaxOutcome {
    inner: Mutex<Option<SyntaxResult>>,
    revision: u64,
    mode: HighlightModeKind,
    retry_after_millis: Option<u64>,
    parse_micros: u64,
    query_micros: u64,
    symbols_requested: bool,
    symbols: Option<SymbolList>,
    symbols_micros: u64,
}

/// Campos de cada símbolo em `SymbolList::entries` (`u64` little-endian): tipo,
/// nível, início e fim da definição, início e fim do nome (bytes do documento),
/// início e tamanho do rótulo em `labels` (bytes UTF-8) e linha do nome (a partir de 0).
#[uniffi::export]
pub fn symbol_entry_fields() -> u32 {
    9
}

/// Símbolos do documento (bloco 7), empacotados (ADR 0002): um registro só, com os
/// campos numéricos em bytes e os rótulos concatenados.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SymbolList {
    pub entries: Vec<u8>,
    pub labels: String,
}

fn pack_symbols(symbols: &[orka_core::symbols::Symbol]) -> SymbolList {
    let mut entries = Vec::with_capacity(symbols.len() * 72);
    let mut labels = String::new();
    for s in symbols {
        let fields = [s.kind as u64, s.depth as u64, s.range.start as u64, s.range.end as u64, s.name_range.start as u64, s.name_range.end as u64, labels.len() as u64, s.label.len() as u64, s.line as u64];
        for f in fields {
            entries.extend_from_slice(&f.to_le_bytes());
        }
        labels.push_str(&s.label);
    }
    SymbolList { entries, labels }
}

#[uniffi::export]
impl SyntaxOutcome {
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn mode(&self) -> HighlightModeKind {
        self.mode
    }
    /// No modo janela por latência: depois de quantos milissegundos sem pedidos o app
    /// deve mandar um pedido para a nova tentativa do modo completo.
    pub fn retry_after_millis(&self) -> Option<u64> {
        self.retry_after_millis
    }
    /// Tempo do reparse e da consulta, em microssegundos (instrumentação).
    pub fn parse_micros(&self) -> u64 {
        self.parse_micros
    }
    pub fn query_micros(&self) -> u64 {
        self.query_micros
    }
    /// Este resultado responde a um pedido de símbolos.
    pub fn symbols_requested(&self) -> bool {
        self.symbols_requested
    }
    /// Símbolos do documento, na revisão deste resultado; `None` fora do modo
    /// completo (a lista seria parcial) ou quando não foram pedidos.
    pub fn symbols(&self) -> Option<SymbolList> {
        self.symbols.clone()
    }
    /// Tempo da extração dos símbolos, em microssegundos (instrumentação).
    pub fn symbols_micros(&self) -> u64 {
        self.symbols_micros
    }
}

/// Parser e árvore de um documento. Use só de uma fila de segundo plano, em série:
/// todo pedido emitido precisa passar por `process`, na ordem.
#[derive(uniffi::Object)]
pub struct SyntaxWorker {
    inner: Mutex<Highlighter>,
}

#[uniffi::export]
impl SyntaxWorker {
    /// Processa um pedido. `None`: agrupado ou cancelado (há um pedido mais novo).
    pub fn process(&self, job: Arc<SyntaxJob>) -> Option<Arc<SyntaxOutcome>> {
        let mut h = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let mut r = h.process(&job.inner)?;
        let symbols = r.symbols.take().map(|s| pack_symbols(&s));
        Some(Arc::new(SyntaxOutcome {
            symbols_requested: r.symbols_requested,
            symbols,
            symbols_micros: r.symbols_time.as_micros() as u64,
            revision: r.revision,
            mode: r.mode.into(),
            retry_after_millis: r.retry_after.map(|d| d.as_millis() as u64),
            parse_micros: r.parse_time.as_micros() as u64,
            query_micros: r.query_time.as_micros() as u64,
            inner: Mutex::new(Some(r)),
        }))
    }
}

/// Quádruplas `u32` em bytes little-endian (ADR 0004, §3).
fn pack_u32(values: Vec<u32>) -> Vec<u8> {
    let mut out = Vec::with_capacity(values.len() * 4);
    for v in values {
        out.extend_from_slice(&v.to_le_bytes());
    }
    out
}

#[uniffi::export]
impl CoreDocument {
    /// Liga o destaque se o nome do arquivo tem uma linguagem conhecida (`.rs`) e
    /// devolve o trabalhador da fila de segundo plano. `None`: sem destaque.
    pub fn enable_syntax(&self, file_name: String) -> Option<Arc<SyntaxWorker>> {
        let language = SyntaxLanguage::from_path(Path::new(&file_name))?;
        self.doc().enable_syntax(language);
        Some(Arc::new(SyntaxWorker { inner: Mutex::new(Highlighter::new(language)) }))
    }

    /// Desliga o destaque (o arquivo deixou de ter uma linguagem conhecida).
    pub fn disable_syntax(&self) {
        self.doc().disable_syntax();
    }

    /// Pedido das linhas visíveis `first_line..first_line+line_count`, destacando também
    /// `margin_lines` de cada lado. Barato: pode rodar a cada tecla. Marca o pedido
    /// anterior como superado.
    pub fn syntax_request(&self, first_line: u64, line_count: u64, margin_lines: u64) -> Option<Arc<SyntaxJob>> {
        self.doc().syntax_request(first_line, line_count, margin_lines).map(|inner| Arc::new(SyntaxJob { inner }))
    }

    /// Pedido com o viewport e o trecho a destacar em bytes (segmentos de linhas longas).
    pub fn syntax_request_bytes(&self, viewport_start: u64, viewport_end: u64, range_start: u64, range_end: u64) -> Option<Arc<SyntaxJob>> {
        self.doc().syntax_request_bytes(viewport_start as usize..viewport_end as usize, range_start as usize..range_end as usize).map(|inner| Arc::new(SyntaxJob { inner }))
    }

    /// Pedido de destaque que também pede os símbolos do documento (bloco 7). Nunca é
    /// agrupado nem cancelado pelo trabalhador.
    pub fn symbols_request(&self, viewport_start: u64, viewport_end: u64, range_start: u64, range_end: u64) -> Option<Arc<SyntaxJob>> {
        self.doc().symbols_request(viewport_start as usize..viewport_end as usize, range_start as usize..range_end as usize).map(|inner| Arc::new(SyntaxJob { inner }))
    }

    /// Aceita um resultado (só se for o mais novo; deslocado pelas edições feitas
    /// depois dele). Devolve se os estilos exibidos mudaram.
    pub fn accept_syntax(&self, outcome: Arc<SyntaxOutcome>) -> bool {
        let Some(r) = outcome.inner.lock().unwrap_or_else(|e| e.into_inner()).take() else { return false };
        self.doc().accept_syntax(r)
    }

    pub fn highlight_mode(&self) -> Option<HighlightModeKind> {
        self.doc().highlight_mode().map(Into::into)
    }

    /// O destaque do viewport está parcial (viewport acima de 1 MiB no modo janela).
    pub fn highlight_partial(&self) -> bool {
        self.doc().highlight_partial()
    }

    /// Estilos das linhas visíveis: quádruplas `[linha, início16, comprimento16,
    /// estilo]` (`u32` little-endian), colunas relativas ao início da linha; só os
    /// primeiros `max_bytes` de cada linha.
    pub fn syntax_lines(&self, first_line: u64, count: u64, max_bytes: u64) -> Vec<u8> {
        pack_u32(self.doc().syntax_lines(first_line, count, max_bytes))
    }

    /// Estilos de um segmento `from..to` (bytes a partir do início da linha `line`),
    /// com colunas UTF-16 relativas a `from` (linhas longas, R1).
    pub fn syntax_runs(&self, line: u64, from: u64, to: u64) -> Vec<u8> {
        pack_u32(self.doc().syntax_runs(line, from, to))
    }
}

#[cfg(feature = "fault-injection")]
mod fault_injection {
    use std::fs::File;
    use std::io;
    use std::path::Path;

    use orka_core::sys::{FullSyncError, RealSys, Sys};

    use super::*;

    /// Falha simulada na sincronização (B5.13: levar os três níveis ao Swift).
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    pub enum InjectedFault {
        None,
        FullSyncUnsupported,
        DirectorySyncFails,
    }

    struct FaultSys(InjectedFault);

    impl Sys for FaultSys {
        fn write_all(&self, file: &mut File, bytes: &[u8]) -> io::Result<()> {
            RealSys.write_all(file, bytes)
        }
        fn full_fsync(&self, file: &File) -> Result<(), FullSyncError> {
            if self.0 == InjectedFault::FullSyncUnsupported { Err(FullSyncError::Unsupported) } else { RealSys.full_fsync(file) }
        }
        fn fsync(&self, file: &File) -> io::Result<()> {
            RealSys.fsync(file)
        }
        fn copy_metadata(&self, from: &Path, to: &Path) -> io::Result<()> {
            RealSys.copy_metadata(from, to)
        }
        fn rename(&self, from: &Path, to: &Path) -> io::Result<()> {
            RealSys.rename(from, to)
        }
        fn fsync_dir(&self, dir: &Path) -> io::Result<()> {
            if self.0 == InjectedFault::DirectorySyncFails { Err(io::Error::other("falha injetada")) } else { RealSys.fsync_dir(dir) }
        }
    }

    /// Falha simulada na gravação da cópia de recuperação (D2).
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    pub enum InjectedRecoveryFault {
        NoSpace,
        WriteFails,
        RenameFails,
    }

    struct RecoveryFaultSys(InjectedRecoveryFault);

    impl Sys for RecoveryFaultSys {
        fn write_all(&self, file: &mut File, bytes: &[u8]) -> io::Result<()> {
            match self.0 {
                InjectedRecoveryFault::NoSpace => Err(io::Error::from_raw_os_error(28)),
                InjectedRecoveryFault::WriteFails => Err(io::Error::other("falha injetada")),
                InjectedRecoveryFault::RenameFails => RealSys.write_all(file, bytes),
            }
        }
        fn full_fsync(&self, file: &File) -> Result<(), FullSyncError> {
            RealSys.full_fsync(file)
        }
        fn fsync(&self, file: &File) -> io::Result<()> {
            RealSys.fsync(file)
        }
        fn copy_metadata(&self, from: &Path, to: &Path) -> io::Result<()> {
            RealSys.copy_metadata(from, to)
        }
        fn rename(&self, from: &Path, to: &Path) -> io::Result<()> {
            if self.0 == InjectedRecoveryFault::RenameFails { Err(io::Error::other("falha injetada")) } else { RealSys.rename(from, to) }
        }
        fn fsync_dir(&self, dir: &Path) -> io::Result<()> {
            RealSys.fsync_dir(dir)
        }
    }

    #[uniffi::export]
    impl RecoveryCopy {
        pub fn write_with_injected_fault(&self, dir: String, id: String, label: String, fault: InjectedRecoveryFault) -> Result<(), RecoveryFailure> {
            self.inner.write_with(&RecoveryFaultSys(fault), Path::new(&dir), &id, &label)?;
            Ok(())
        }
    }

    /// Orçamento do destaque injetado (testes das transições de modo no app).
    #[derive(Debug, Clone, Copy, uniffi::Record)]
    pub struct InjectedHighlightBudget {
        pub complete_limit: u64,
        pub window_limit: u64,
        pub slow_reparse_millis: u64,
        pub retry_idle_millis: u64,
        pub retry_idle_max_millis: u64,
        pub retry_reset_after_millis: u64,
    }

    #[uniffi::export]
    impl CoreDocument {
        /// Como `enable_syntax`, com outro orçamento (só para testes).
        pub fn enable_syntax_with_budget(&self, file_name: String, budget: InjectedHighlightBudget) -> Option<Arc<SyntaxWorker>> {
            use std::time::Duration;
            use orka_core::syntax::HighlightBudget;
            let language = SyntaxLanguage::from_path(Path::new(&file_name))?;
            self.doc().enable_syntax(language);
            let b = HighlightBudget {
                complete_limit: budget.complete_limit as usize,
                window_limit: budget.window_limit as usize,
                slow_reparse: Duration::from_millis(budget.slow_reparse_millis),
                retry_idle: Duration::from_millis(budget.retry_idle_millis),
                retry_idle_max: Duration::from_millis(budget.retry_idle_max_millis),
                retry_reset_after: Duration::from_millis(budget.retry_reset_after_millis),
                ..HighlightBudget::default()
            };
            Some(Arc::new(SyntaxWorker { inner: Mutex::new(Highlighter::with_budget(language, b)) }))
        }

        pub fn save_with_injected_fault(&self, fault: InjectedFault) -> Result<SaveOutcome, SaveFailure> {
            Ok(self.doc().save_with(&FaultSys(fault))?.into())
        }
    }
}
