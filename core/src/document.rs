//! Documento: abrir sem modificar o original, salvar com substituição atômica.
//!
//! Regras do bloco 1 (B2):
//! - abrir nunca grava no arquivo; falhas não alteram nada;
//! - sem normalização: BOM, fins de linha e ausência de quebra final são preservados;
//! - salvar recusa se o arquivo mudou fora do Puga desde a abertura (comparação byte a
//!   byte com o instantâneo, não só tamanho e data);
//! - temporário na mesma pasta → metadados → `F_FULLFSYNC` (ou `fsync` só se não
//!   suportado) → troca atômica → `fsync` da pasta.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};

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
    /// O arquivo mudou fora do Puga desde a abertura (ou o último salvamento).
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
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct DiskState {
    pub(crate) dev: u64,
    pub(crate) ino: u64,
    pub(crate) size: u64,
}

/// O arquivo em disco ainda é o que o Puga abriu ou salvou por último? (bloco 4, D2)
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiskStatus {
    /// Mesmo arquivo, mesmos bytes (ou documento sem arquivo).
    Unchanged,
    /// Alterado ou substituído fora do Puga.
    Modified { reason: String },
    /// Apagado ou movido.
    Missing,
    /// Não deu para ler agora (permissão, erro de E/S): nada a concluir.
    Unreadable { message: String },
}

pub struct Document {
    /// Caminho real (symlinks resolvidos): é nele que o conteúdo é gravado.
    target: PathBuf,
    pub(crate) rope: Rope,
    /// Conteúdo que está no disco segundo o Puga (abertura ou último salvamento).
    pub(crate) snapshot: Rope,
    /// O disco tem BOM antes de `snapshot`? (Igual a `bom`, exceto depois de
    /// "Manter minha versão" sobre um arquivo alterado por fora.)
    pub(crate) snapshot_bom: bool,
    pub(crate) bom: bool,
    pub(crate) disk: DiskState,
    /// Hash do conteúdo em disco (BOM + `snapshot`), calculado na primeira cópia de
    /// recuperação, em segundo plano, e renovado a cada abertura ou salvamento (D2).
    pub(crate) saved_hash: Arc<OnceLock<u64>>,
    /// O disco não confere com o que o Puga sabe dele, por um motivo já conhecido (a
    /// cópia recuperada é mais nova que o arquivo): salvar recusa até "Salvar como…"
    /// ou "Manter minha versão" (D2).
    pub(crate) disk_note: Option<String>,
    /// Documento novo, ainda sem arquivo (bloco 4, D1): `target` vazio até o primeiro
    /// "Salvar como…".
    untitled: bool,
    /// Seleção, histórico de desfazer e revisão (bloco 3, `edit.rs`).
    pub(crate) edit: crate::edit::EditState,
    /// Contagem dos terminadores (LF, CRLF, CR isolado) do texto inteiro, calculada na
    /// primeira consulta e mantida a cada edição pelo trecho alterado (bloco 5): o Enter
    /// e as informações do documento não percorrem mais o documento todo. `None`:
    /// recalcular na próxima consulta (depois de trocas que não passam por `apply`).
    pub(crate) endings: std::cell::Cell<Option<text::LineStats>>,
    /// Destaque de sintaxe (bloco 6, ADR 0004): edições pendentes e estilos exibidos.
    /// `None`: destaque desligado para este documento.
    pub(crate) syntax: Option<Box<crate::syntax::SyntaxTracking>>,
    /// Último número de pedido de destaque emitido antes de desligar (religar continua
    /// a numeração: resultados antigos nunca são aceitos).
    pub(crate) syntax_seq_base: u64,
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
            snapshot_bom: bom,
            disk: DiskState { dev: meta.dev(), ino: meta.ino(), size: bytes.len() as u64 },
            saved_hash: Arc::default(),
            disk_note: None,
            endings: std::cell::Cell::new(None),
            syntax: None,
            syntax_seq_base: 0,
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
            snapshot_bom: false,
            disk: DiskState { dev: 0, ino: 0, size: 0 },
            saved_hash: Arc::default(),
            disk_note: None,
            endings: std::cell::Cell::new(Some(text::LineStats::default())),
            syntax: None,
            syntax_seq_base: 0,
            untitled: true,
            edit: crate::edit::EditState::default(),
        }
    }

    /// Documento vazio ligado a `target` (base da recuperação, D2).
    pub(crate) fn new_untitled_at(target: PathBuf) -> Document {
        Document { target, untitled: false, ..Document::new_untitled() }
    }

    /// Caminho do arquivo (vazio se sem título).
    pub(crate) fn info_path(&self) -> PathBuf {
        self.target.clone()
    }

    /// Ainda sem arquivo?
    pub fn is_untitled(&self) -> bool {
        self.untitled
    }

    /// Terminadores do texto inteiro (da contagem mantida; percorre o texto só se ela
    /// ainda não existe). `lines` segue a regra de `text::line_stats`.
    pub fn ending_stats(&self) -> text::LineStats {
        let mut s = match self.endings.get() {
            Some(s) => s,
            None => {
                let s = text::line_stats(self.rope.chunks());
                self.endings.set(Some(s));
                s
            }
        };
        let len = self.rope.byte_len();
        let breaks = s.lf + s.crlf + s.lone_cr;
        s.lines = if len == 0 {
            0
        } else if matches!(self.rope.byte(len - 1), b'\n' | b'\r') {
            breaks
        } else {
            breaks + 1
        };
        s
    }

    /// Terminadores do trecho `a..b` com um byte de contexto de cada lado (estendido até
    /// limites de caractere): um par `\r\n` só depende de bytes vizinhos, então a
    /// diferença entre este trecho antes e depois de uma edição é a diferença no texto
    /// inteiro.
    pub(crate) fn window_endings(&self, a: usize, b: usize) -> text::LineStats {
        let len = self.rope.byte_len();
        let mut lo = a.saturating_sub(1);
        while lo > 0 && !self.rope.is_char_boundary(lo) {
            lo -= 1;
        }
        let mut hi = (b + 1).min(len);
        while hi < len && !self.rope.is_char_boundary(hi) {
            hi += 1;
        }
        text::line_stats(self.rope.byte_slice(lo..hi).chunks())
    }

    pub fn info(&self) -> DocumentInfo {
        let stats = self.ending_stats();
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
        self.snapshot_bom = self.bom;
        self.saved_hash = Arc::default();
        self.disk_note = None;
        self.edit.mark_saved();
        self.disk = DiskState { dev: new_meta.dev(), ino: new_meta.ino(), size: new_meta.len() };

        // 6. fsync da pasta: garantia menor que F_FULLFSYNC; falha não desfaz a troca.
        if let Err(e) = sys.fsync_dir(dir) {
            durability = Durability::NoGuarantee;
            note = Some(format!("gravado, sem garantia de durabilidade: fsync da pasta falhou: {e}"));
        }
        Ok(SaveReport { durability, note })
    }

    /// O arquivo em disco ainda é o que o Puga abriu ou salvou por último?
    /// Compara identidade, tamanho e todos os bytes com o instantâneo.
    pub fn verify_unchanged(&self) -> Result<(), SaveError> {
        if self.untitled {
            return Err(SaveError::Untitled);
        }
        let modified = |reason: &str| SaveError::ExternallyModified { reason: reason.into() };
        match self.compare_disk() {
            Ok(()) => Ok(()),
            Err(DiskDiff::Missing) => Err(modified("o arquivo foi apagado ou movido")),
            Err(DiskDiff::Changed(reason)) => Err(modified(&reason)),
            Err(DiskDiff::Io(e)) => Err(save_error(SaveStage::Verify, e)),
        }
    }

    /// Situação do arquivo em disco (alteração externa, D2). Só lê; nunca grava.
    pub fn disk_status(&self) -> DiskStatus {
        if self.untitled {
            return DiskStatus::Unchanged;
        }
        match self.compare_disk() {
            Ok(()) => DiskStatus::Unchanged,
            Err(DiskDiff::Missing) => DiskStatus::Missing,
            Err(DiskDiff::Changed(reason)) => DiskStatus::Modified { reason },
            Err(DiskDiff::Io(e)) => DiskStatus::Unreadable { message: e.to_string() },
        }
    }

    fn compare_disk(&self) -> Result<(), DiskDiff> {
        if let Some(note) = &self.disk_note {
            return Err(DiskDiff::Changed(note.clone()));
        }
        let mut file = match File::open(&self.target) {
            Ok(f) => f,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Err(DiskDiff::Missing),
            Err(e) => return Err(DiskDiff::Io(e)),
        };
        let meta = file.metadata().map_err(DiskDiff::Io)?;
        if !meta.is_file() || meta.dev() != self.disk.dev || meta.ino() != self.disk.ino {
            return Err(DiskDiff::Changed("o arquivo foi substituído por outro".into()));
        }
        if meta.len() != self.disk.size {
            return Err(DiskDiff::Changed("o tamanho mudou".into()));
        }
        // Comparação byte a byte com o instantâneo (tamanho e data não bastam).
        let mut expected = ExpectedBytes::new(self.snapshot_bom, &self.snapshot);
        let mut buf = vec![0u8; BLOCK];
        loop {
            let n = file.read(&mut buf).map_err(DiskDiff::Io)?;
            if n == 0 {
                break;
            }
            if !expected.matches(&buf[..n]) {
                return Err(DiskDiff::Changed("o conteúdo mudou".into()));
            }
        }
        if !expected.is_done() {
            return Err(DiskDiff::Changed("o conteúdo mudou".into()));
        }
        Ok(())
    }

    /// "Manter minha versão" (D2): o arquivo mudou fora do Puga e o usuário escolheu
    /// manter o texto do editor. Passa a considerar o conteúdo atual do disco como o
    /// conhecido, para que o próximo salvamento grave por cima dessa alteração externa
    /// por escolha explícita. Não grava nada; o texto e o histórico não mudam, e o
    /// documento continua com alterações não salvas.
    pub fn adopt_disk_version(&mut self) -> Result<(), OpenError> {
        if self.untitled {
            return Ok(());
        }
        let (bytes, meta) = read_regular(&self.target)?;
        if text::unsupported_bom(&bytes).is_some() {
            return Err(OpenError::UnsupportedEncoding { encoding: text::unsupported_bom(&bytes).unwrap_or_default().into() });
        }
        let bom = bytes.starts_with(UTF8_BOM);
        let body = &bytes[if bom { UTF8_BOM.len() } else { 0 }..];
        let s = std::str::from_utf8(body).map_err(|e| OpenError::InvalidUtf8 { offset: e.valid_up_to() as u64 })?;
        self.snapshot = Rope::from(s);
        self.snapshot_bom = bom;
        self.disk = DiskState { dev: meta.dev(), ino: meta.ino(), size: bytes.len() as u64 };
        self.saved_hash = Arc::default();
        self.disk_note = None;
        self.edit.mark_unsaved();
        Ok(())
    }
}

/// Lê um arquivo comum inteiro (sem seguir FIFOs nem dispositivos).
pub(crate) fn read_regular(path: &Path) -> Result<(Vec<u8>, fs::Metadata), OpenError> {
    let pre = fs::metadata(path).map_err(open_error)?;
    if pre.is_dir() {
        return Err(OpenError::IsDirectory);
    }
    if !pre.is_file() {
        return Err(OpenError::NotRegularFile);
    }
    let mut file = File::open(path).map_err(open_error)?;
    let meta = file.metadata().map_err(open_error)?;
    if !meta.is_file() {
        return Err(OpenError::NotRegularFile);
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.read_to_end(&mut bytes).map_err(open_error)?;
    Ok((bytes, meta))
}

enum DiskDiff {
    Missing,
    Changed(String),
    Io(io::Error),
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
