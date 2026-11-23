//! Documento: abrir sem modificar o original, salvar com substituição atômica.
//!
//! Regras do bloco 1 (B2):
//! - abrir nunca grava no arquivo; falhas não alteram nada;
//! - sem normalização: BOM, fins de linha e ausência de quebra final são preservados;
//! - salvar recusa se o arquivo mudou fora do Orka desde a abertura (comparação byte a
//!   byte com o instantâneo, não só tamanho e data);
//! - temporário na mesma pasta → metadados → `F_FULLFSYNC` (ou `fsync` só se não
//!   suportado) → troca atômica → `fsync` da pasta.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crop::Rope;

use crate::sys::{FullSyncError, RealSys, Sys};
use crate::text::{self, Encoding, LineEndings, UTF8_BOM};

/// Tamanho dos blocos de leitura e de gravação.
const BLOCK: usize = 1 << 20;

/// Por que a abertura falhou. Em todos os casos, nada foi alterado.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OpenError {
    NotFound,
    PermissionDenied,
    IsDirectory,
    NotRegularFile,
    /// Bytes que não são UTF-8 válido, a partir de `offset` (contado sem o BOM).
    InvalidUtf8 { offset: u64 },
    /// Codificação reconhecida pelo BOM e recusada (sem conversão).
    UnsupportedEncoding { encoding: String },
    Io { message: String },
}

/// Etapa do salvamento em que a falha ocorreu.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SaveStage {
    Verify,
    CreateTemp,
    Write,
    Metadata,
    Sync,
    Rename,
}

/// Por que o salvamento falhou. Em todos os casos, o original está intacto e nenhum
/// temporário ficou para trás (a remoção do temporário é conferida nos testes).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SaveError {
    /// Documento novo, ainda sem arquivo: só "Salvar como…" (bloco 4, D1).
    Untitled,
    /// O arquivo mudou fora do Orka desde a abertura (ou o último salvamento).
    ExternallyModified { reason: String },
    PermissionDenied { stage: SaveStage },
    Io { stage: SaveStage, message: String },
}

/// Durabilidade alcançada por um salvamento bem-sucedido.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Durability {
    /// `F_FULLFSYNC` no arquivo e `fsync` da pasta bem-sucedidos.
    Complete,
    /// O volume não suporta `F_FULLFSYNC`; o arquivo foi sincronizado com `fsync`, que
    /// não pede a descarga do cache interno do dispositivo.
    Reduced,
    /// A troca aconteceu, mas o `fsync` da pasta falhou: gravado, sem garantia.
    NoGuarantee,
}

/// Resultado de um salvamento bem-sucedido.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SaveReport {
    pub durability: Durability,
    /// Detalhe da sincronização quando a durabilidade não é completa.
    pub note: Option<String>,
}

/// Informações exibidas pelo app.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DocumentInfo {
    pub name: String,
    pub path: PathBuf,
    pub size_bytes: u64,
    pub lines: u64,
    pub encoding: Encoding,
    pub line_endings: LineEndings,
}

/// Identidade e tamanho do arquivo em disco no último ponto conhecido.
#[derive(Debug, Clone, Copy)]
struct DiskState {
    dev: u64,
    ino: u64,
    size: u64,
}

pub struct Document {
    /// Caminho real (symlinks resolvidos): é nele que o conteúdo é gravado.
    target: PathBuf,
    pub(crate) rope: Rope,
    /// Conteúdo que está no disco segundo o Orka (abertura ou último salvamento).
    snapshot: Rope,
    bom: bool,
    disk: DiskState,
    /// Documento novo, ainda sem arquivo (bloco 4, D1): `target` vazio até o primeiro
    /// "Salvar como…".
    untitled: bool,
    /// Seleção, histórico de desfazer e revisão (bloco 3, `edit.rs`).
    pub(crate) edit: crate::edit::EditState,
}

fn open_error(e: io::Error) -> OpenError {
    match e.kind() {
        io::ErrorKind::NotFound => OpenError::NotFound,
        io::ErrorKind::PermissionDenied => OpenError::PermissionDenied,
        io::ErrorKind::IsADirectory => OpenError::IsDirectory,
        _ => OpenError::Io { message: e.to_string() },
    }
}

fn save_error(stage: SaveStage, e: io::Error) -> SaveError {
    if e.kind() == io::ErrorKind::PermissionDenied {
        SaveError::PermissionDenied { stage }
    } else {
        SaveError::Io { stage, message: e.to_string() }
    }
}

impl Document {
    /// Abre `path` só para leitura. Nunca grava no arquivo.
    pub fn open(path: &Path) -> Result<Document, OpenError> {
        let target = fs::canonicalize(path).map_err(open_error)?;
        // Tipo conferido antes de abrir: abrir um FIFO ou dispositivo poderia bloquear.
        let pre = fs::metadata(&target).map_err(open_error)?;
        if pre.is_dir() {
            return Err(OpenError::IsDirectory);
        }
        if !pre.is_file() {
            return Err(OpenError::NotRegularFile);
        }
        let mut file = File::open(&target).map_err(open_error)?;
        // Identidade do que foi de fato aberto (fstat), não do caminho.
        let meta = file.metadata().map_err(open_error)?;
        if meta.is_dir() {
            return Err(OpenError::IsDirectory);
        }
        if !meta.is_file() {
            return Err(OpenError::NotRegularFile);
        }
        let mut bytes = Vec::with_capacity(meta.len() as usize);
        file.read_to_end(&mut bytes).map_err(open_error)?;

        if let Some(encoding) = text::unsupported_bom(&bytes) {
            return Err(OpenError::UnsupportedEncoding { encoding: encoding.into() });
        }
        let bom = bytes.starts_with(UTF8_BOM);
        let body = &bytes[if bom { UTF8_BOM.len() } else { 0 }..];
        let s = std::str::from_utf8(body).map_err(|e| OpenError::InvalidUtf8 { offset: e.valid_up_to() as u64 })?;
        let rope = Rope::from(s);
        Ok(Document {
            target,
            snapshot: rope.clone(),
            rope,
            bom,
            disk: DiskState { dev: meta.dev(), ino: meta.ino(), size: bytes.len() as u64 },
            untitled: false,
            edit: crate::edit::EditState::default(),
        })
    }

    /// Documento novo e vazio, sem arquivo (UTF-8, sem BOM). Salvar exige
    /// "Salvar como…"; até lá nada é gravado em lugar nenhum.
    pub fn new_untitled() -> Document {
        Document {
            target: PathBuf::new(),
            snapshot: Rope::new(),
            rope: Rope::new(),
            bom: false,
            disk: DiskState { dev: 0, ino: 0, size: 0 },
            untitled: true,
            edit: crate::edit::EditState::default(),
        }
    }

    /// Ainda sem arquivo?
    pub fn is_untitled(&self) -> bool {
        self.untitled
    }

    pub fn info(&self) -> DocumentInfo {
        let stats = text::line_stats(self.rope.chunks());
        DocumentInfo {
            name: self.target.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
            path: self.target.clone(),
            size_bytes: self.byte_len(&self.rope),
            lines: stats.lines,
            encoding: if self.bom { Encoding::Utf8WithBom } else { Encoding::Utf8 },
            line_endings: stats.endings(),
        }
    }

    /// Conteúdo exato do documento (BOM incluído), como será gravado.
    pub fn bytes(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.byte_len(&self.rope) as usize);
        if self.bom {
            out.extend_from_slice(UTF8_BOM);
        }
        for chunk in self.rope.chunks() {
            out.extend_from_slice(chunk.as_bytes());
        }
        out
    }

    fn byte_len(&self, rope: &Rope) -> u64 {
        rope.byte_len() as u64 + if self.bom { UTF8_BOM.len() as u64 } else { 0 }
    }

    /// Salva no arquivo de origem com o sistema real.
    pub fn save(&mut self) -> Result<SaveReport, SaveError> {
        self.save_with(&RealSys)
    }

    /// Salva usando `sys` para as operações de sistema (os testes injetam falhas aqui).
    pub fn save_with(&mut self, sys: &dyn Sys) -> Result<SaveReport, SaveError> {
        // Um grupo de desfazer aberto termina no salvamento: o que vier depois é outra
        // unidade (senão "modificado" não acompanharia o conteúdo).
        self.end_undo_group();
        if self.untitled {
            return Err(SaveError::Untitled);
        }
        // 1. Alteração externa, imediatamente antes de gravar. Uma alteração entre esta
        //    verificação e a troca (etapa 5) não é detectável: limitação documentada.
        self.verify_unchanged()?;

        let dir = self.target.parent().ok_or(SaveError::Io { stage: SaveStage::CreateTemp, message: "arquivo sem pasta".into() })?.to_path_buf();
        let original_mode = fs::metadata(&self.target).map_err(|e| save_error(SaveStage::Metadata, e))?.permissions().mode();

        // 2. Temporário exclusivo na mesma pasta, criado só para o dono.
        let tmp = temp_path(&dir, &self.target);
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&tmp)
            .map_err(|e| save_error(SaveStage::CreateTemp, e))?;

        let target = self.target.clone();
        let result = self.write_and_replace(sys, &mut file, &tmp, &dir, &target, original_mode, Some(&target));
        if result.is_err() {
            drop(file);
            let _ = fs::remove_file(&tmp);
        }
        result
    }

    /// "Salvar como…" (bloco 3, E3): grava o conteúdo em `path`, com a mesma gravação
    /// atômica e a mesma sincronização do salvamento normal, e passa a editar `path`.
    /// Não verifica alteração externa: é outro arquivo, escolhido pelo usuário. Se
    /// `path` já existe (o usuário confirmou substituir), suas permissões, ACL e
    /// atributos estendidos são preservados; um symlink grava no destino. Se não
    /// existe, é criado com permissão 0644.
    pub fn save_as(&mut self, path: &Path) -> Result<SaveReport, SaveError> {
        self.save_as_with(&RealSys, path)
    }

    pub fn save_as_with(&mut self, sys: &dyn Sys, path: &Path) -> Result<SaveReport, SaveError> {
        self.end_undo_group();
        let (dest, mode, existing) = match fs::metadata(path) {
            Ok(meta) if meta.is_dir() => return Err(SaveError::Io { stage: SaveStage::CreateTemp, message: "o destino é uma pasta".into() }),
            Ok(meta) => (fs::canonicalize(path).map_err(|e| save_error(SaveStage::CreateTemp, e))?, meta.permissions().mode(), true),
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                let parent = path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."));
                let name = path.file_name().ok_or(SaveError::Io { stage: SaveStage::CreateTemp, message: "destino sem nome de arquivo".into() })?;
                (fs::canonicalize(parent).map_err(|e| save_error(SaveStage::CreateTemp, e))?.join(name), 0o644, false)
            }
            Err(e) => return Err(save_error(SaveStage::CreateTemp, e)),
        };
        let dir = dest.parent().ok_or(SaveError::Io { stage: SaveStage::CreateTemp, message: "arquivo sem pasta".into() })?.to_path_buf();
        let tmp = temp_path(&dir, &dest);
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&tmp)
            .map_err(|e| save_error(SaveStage::CreateTemp, e))?;
        let metadata_from = existing.then_some(dest.as_path());
        let result = self.write_and_replace(sys, &mut file, &tmp, &dir, &dest, mode, metadata_from);
        if result.is_err() {
            drop(file);
            let _ = fs::remove_file(&tmp);
        }
        result
    }

    #[allow(clippy::too_many_arguments)]
    fn write_and_replace(&mut self, sys: &dyn Sys, file: &mut File, tmp: &Path, dir: &Path, dest: &Path, mode: u32, metadata_from: Option<&Path>) -> Result<SaveReport, SaveError> {
        // 2. Conteúdo exato, em blocos.
        let mut buf = Vec::with_capacity(BLOCK);
        if self.bom {
            buf.extend_from_slice(UTF8_BOM);
        }
        for chunk in self.rope.chunks() {
            buf.extend_from_slice(chunk.as_bytes());
            if buf.len() >= BLOCK {
                sys.write_all(file, &buf).map_err(|e| save_error(SaveStage::Write, e))?;
                buf.clear();
            }
        }
        if !buf.is_empty() {
            sys.write_all(file, &buf).map_err(|e| save_error(SaveStage::Write, e))?;
        }

        // 3. Metadados: permissões do original, depois ACL e atributos estendidos.
        file.set_permissions(fs::Permissions::from_mode(mode)).map_err(|e| save_error(SaveStage::Metadata, e))?;
        if let Some(from) = metadata_from {
            sys.copy_metadata(from, tmp).map_err(|e| save_error(SaveStage::Metadata, e))?;
        }

        // 4. F_FULLFSYNC; `fsync` só se o sistema indicar que não é suportado.
        let mut durability = Durability::Complete;
        let mut note = None;
        match sys.full_fsync(file) {
            Ok(()) => {}
            Err(FullSyncError::Unsupported) => {
                sys.fsync(file).map_err(|e| SaveError::Io { stage: SaveStage::Sync, message: format!("F_FULLFSYNC não suportado e fsync falhou: {e}") })?;
                durability = Durability::Reduced;
                note = Some("o volume não suporta F_FULLFSYNC; usado fsync, sem a descarga do cache interno do dispositivo".into());
            }
            Err(FullSyncError::Failed(e)) => {
                return Err(SaveError::Io { stage: SaveStage::Sync, message: format!("F_FULLFSYNC falhou: {e}") });
            }
        }
        let new_meta = file.metadata().map_err(|e| save_error(SaveStage::Sync, e))?;

        // 5. Troca atômica.
        sys.rename(tmp, dest).map_err(|e| save_error(SaveStage::Rename, e))?;

        // A partir daqui o arquivo novo está no lugar: o disco tem o conteúdo da rope.
        self.target = dest.to_path_buf();
        self.untitled = false;
        self.snapshot = self.rope.clone();
        self.edit.mark_saved();
        self.disk = DiskState { dev: new_meta.dev(), ino: new_meta.ino(), size: new_meta.len() };

        // 6. fsync da pasta: garantia menor que F_FULLFSYNC; falha não desfaz a troca.
        if let Err(e) = sys.fsync_dir(dir) {
            durability = Durability::NoGuarantee;
            note = Some(format!("gravado, sem garantia de durabilidade: fsync da pasta falhou: {e}"));
        }
        Ok(SaveReport { durability, note })
    }

    /// O arquivo em disco ainda é o que o Orka abriu ou salvou por último?
    /// Compara identidade, tamanho e todos os bytes com o instantâneo.
    pub fn verify_unchanged(&self) -> Result<(), SaveError> {
        if self.untitled {
            return Err(SaveError::Untitled);
        }
        let modified = |reason: &str| SaveError::ExternallyModified { reason: reason.into() };
        let mut file = match File::open(&self.target) {
            Ok(f) => f,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Err(modified("o arquivo foi apagado ou movido")),
            Err(e) => return Err(save_error(SaveStage::Verify, e)),
        };
        let meta = file.metadata().map_err(|e| save_error(SaveStage::Verify, e))?;
        if !meta.is_file() || meta.dev() != self.disk.dev || meta.ino() != self.disk.ino {
            return Err(modified("o arquivo foi substituído por outro"));
        }
        if meta.len() != self.disk.size {
            return Err(modified("o tamanho mudou"));
        }
        // Comparação byte a byte com o instantâneo (tamanho e data não bastam).
        let mut expected = ExpectedBytes::new(self.bom, &self.snapshot);
        let mut buf = vec![0u8; BLOCK];
        loop {
            let n = file.read(&mut buf).map_err(|e| save_error(SaveStage::Verify, e))?;
            if n == 0 {
                break;
            }
            if !expected.matches(&buf[..n]) {
                return Err(modified("o conteúdo mudou"));
            }
        }
        if !expected.is_done() {
            return Err(modified("o conteúdo mudou"));
        }
        Ok(())
    }
}

/// Percorre BOM + pedaços do instantâneo comparando com blocos lidos do disco.
struct ExpectedBytes<'a> {
    bom_left: &'static [u8],
    chunks: crop::iter::Chunks<'a>,
    current: &'a [u8],
}

impl<'a> ExpectedBytes<'a> {
    fn new(bom: bool, rope: &'a Rope) -> Self {
        ExpectedBytes { bom_left: if bom { UTF8_BOM } else { b"" }, chunks: rope.chunks(), current: b"" }
    }

    /// `got` continua exatamente o conteúdo esperado?
    fn matches(&mut self, mut got: &[u8]) -> bool {
        while !got.is_empty() {
            if !self.bom_left.is_empty() {
                let n = self.bom_left.len().min(got.len());
                if self.bom_left[..n] != got[..n] {
                    return false;
                }
                self.bom_left = &self.bom_left[n..];
                got = &got[n..];
                continue;
            }
            if self.current.is_empty() {
                match self.chunks.next() {
                    Some(c) => {
                        self.current = c.as_bytes();
                        continue;
                    }
                    None => return false, // o disco tem bytes a mais
                }
            }
            let n = self.current.len().min(got.len());
            if self.current[..n] != got[..n] {
                return false;
            }
            self.current = &self.current[n..];
            got = &got[n..];
        }
        true
    }

    /// Todo o conteúdo esperado foi consumido?
    fn is_done(&mut self) -> bool {
        self.bom_left.is_empty() && self.current.is_empty() && self.chunks.all(|c| c.is_empty())
    }
}

fn temp_path(dir: &Path, target: &Path) -> PathBuf {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let name = target.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    dir.join(format!(".{name}.orka-{}-{nanos}-{n}.tmp", std::process::id()))
}
