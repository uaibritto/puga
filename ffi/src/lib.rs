//! Fronteira Rust/Swift do Orka (ADR 0002), bloco 1.
//!
//! Só converte tipos entre `orka-core` e o Swift; nenhuma regra de negócio mora aqui.
//! - APIs de grão grosso: abrir, informações, conteúdo, salvar.
//! - Conteúdo atravessa empacotado em bytes (`Vec<u8>` → `Data`), nunca item a item.
//! - Erros atravessam como enums tipados (`throws` no Swift); nenhum pânico atravessa.
//! - Não há `unsafe` neste arquivo.

use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard};

use orka_core::{Document, DocumentInfo, Durability, Encoding, LineEndings, OpenError, SaveError, SaveReport, SaveStage};

uniffi::setup_scaffolding!();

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
}

// ───────────── só para os testes da fronteira ─────────────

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

    #[uniffi::export]
    impl CoreDocument {
        pub fn save_with_injected_fault(&self, fault: InjectedFault) -> Result<SaveOutcome, SaveFailure> {
            Ok(self.doc().save_with(&FaultSys(fault))?.into())
        }
    }
}
