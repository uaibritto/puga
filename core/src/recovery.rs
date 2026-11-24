//! Recuperação após falha (bloco 4, D2).
//!
//! Uma cópia das alterações não salvas de cada documento, gravada em segundo plano a
//! partir de uma cópia instantânea da rope, numa pasta privada do app. Regras:
//! - a pasta é do usuário, com permissão 0700, e não pode ser um link simbólico; os
//!   arquivos têm permissão 0600;
//! - a cópia nunca é gravada sobre o arquivo do documento: só dentro da pasta, com um
//!   nome formado pelo identificador do documento (letras, dígitos e hífen);
//! - gravação atômica: temporário exclusivo → sincronização → troca de nome → `fsync`
//!   da pasta. A cópia válida anterior só é substituída pela troca de nome, depois que a
//!   nova está completa e sincronizada; uma falha remove só o temporário;
//! - leitura validada: assinatura, versão, hash do cabeçalho, tamanho, hash do conteúdo,
//!   marca final, UTF-8 e identificador igual ao nome do arquivo. Qualquer divergência é
//!   `Corrupt`, e nada é recuperado pela metade.
//!
//! Formato (inteiros little-endian):
//! `ORKAREC\0` · versão u32 · tamanho do cabeçalho u32 · cabeçalho · hash do cabeçalho
//! u64 · conteúdo (sem BOM) · hash do conteúdo u64 · `ORKAEND\0`.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};

use crop::Rope;

use crate::document::{DiskState, Document};
use crate::edit::Selection;
use crate::sys::{FullSyncError, RealSys, Sys};
use crate::text::UTF8_BOM;

/// Extensão dos arquivos de recuperação.
pub const RECOVERY_EXTENSION: &str = "orkarec";

const MAGIC: &[u8; 8] = b"ORKAREC\0";
const TRAILER: &[u8; 8] = b"ORKAEND\0";
const VERSION: u32 = 1;
/// Cabeçalhos maiores que isto são tratados como corrompidos.
const MAX_HEADER: usize = 1 << 20;
const BLOCK: usize = 1 << 20;
/// `ENOSPC` em `<sys/errno.h>` do macOS.
const ENOSPC: i32 = 28;
/// `O_NOFOLLOW` em `<sys/fcntl.h>` do macOS.
const O_NOFOLLOW: i32 = 0x0100;

const FLAG_BOM: u32 = 1;
const FLAG_UNTITLED: u32 = 2;

/// Por que a recuperação falhou.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecoveryError {
    /// A pasta de recuperação não é segura (link simbólico, não é pasta, de outro
    /// usuário) ou o identificador é inválido: nada foi gravado nem lido.
    Unsafe { reason: String },
    /// Arquivo de recuperação danificado ou incompleto: não é recuperado.
    Corrupt { reason: String },
    /// Sem espaço em disco: a cópia anterior, se houver, continua intacta.
    NoSpace,
    Io { message: String },
}

fn io_error(e: io::Error) -> RecoveryError {
    if e.raw_os_error() == Some(ENOSPC) {
        RecoveryError::NoSpace
    } else {
        RecoveryError::Io { message: e.to_string() }
    }
}

/// FNV-1a de 64 bits: detecta corrupção e alteração acidental (não é criptográfico).
#[derive(Clone, Copy)]
pub(crate) struct Fnv(u64);

impl Fnv {
    pub(crate) fn new() -> Self {
        Fnv(0xcbf2_9ce4_8422_2325)
    }
    pub(crate) fn update(&mut self, bytes: &[u8]) {
        let mut h = self.0;
        for &b in bytes {
            h ^= b as u64;
            h = h.wrapping_mul(0x0000_0100_0000_01b3);
        }
        self.0 = h;
    }
    pub(crate) fn finish(self) -> u64 {
        self.0
    }
}

/// Hash de BOM + rope, como estão (ou estariam) no disco.
fn content_hash(bom: bool, rope: &Rope) -> u64 {
    let mut h = Fnv::new();
    if bom {
        h.update(UTF8_BOM);
    }
    for chunk in rope.chunks() {
        h.update(chunk.as_bytes());
    }
    h.finish()
}

/// O identificador vira nome de arquivo: só letras ASCII, dígitos e hífen.
fn check_id(id: &str) -> Result<(), RecoveryError> {
    if id.is_empty() || id.len() > 64 || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
        return Err(RecoveryError::Unsafe { reason: "identificador de documento inválido".into() });
    }
    Ok(())
}

/// Caminho da cópia de recuperação do documento `id` em `dir`.
pub fn recovery_path(dir: &Path, id: &str) -> Result<PathBuf, RecoveryError> {
    check_id(id)?;
    Ok(dir.join(format!("{id}.{RECOVERY_EXTENSION}")))
}

/// Cria (se preciso) e confere a pasta de recuperação: do usuário atual, permissão
/// 0700, não pode ser link simbólico. Uma permissão mais aberta é corrigida para 0700;
/// outro dono ou um link são recusados.
pub fn prepare_recovery_dir(dir: &Path) -> Result<(), RecoveryError> {
    match fs::symlink_metadata(dir) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            if let Some(parent) = dir.parent().filter(|p| !p.as_os_str().is_empty()) {
                fs::create_dir_all(parent).map_err(io_error)?;
            }
            match fs::DirBuilder::new().mode(0o700).create(dir) {
                Ok(()) => {}
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(io_error(e)),
            }
        }
        Err(e) => return Err(io_error(e)),
        Ok(_) => {}
    }
    let meta = fs::symlink_metadata(dir).map_err(io_error)?;
    if meta.file_type().is_symlink() {
        return Err(RecoveryError::Unsafe { reason: "a pasta de recuperação é um link simbólico".into() });
    }
    if !meta.is_dir() {
        return Err(RecoveryError::Unsafe { reason: "o caminho da pasta de recuperação não é uma pasta".into() });
    }
    if meta.uid() != crate::sys::current_uid() {
        return Err(RecoveryError::Unsafe { reason: "a pasta de recuperação pertence a outro usuário".into() });
    }
    if meta.mode() & 0o7777 != 0o700 {
        fs::set_permissions(dir, fs::Permissions::from_mode(0o700)).map_err(io_error)?;
        let again = fs::symlink_metadata(dir).map_err(io_error)?;
        if again.mode() & 0o7777 != 0o700 {
            return Err(RecoveryError::Unsafe { reason: "não foi possível restringir a pasta de recuperação a 0700".into() });
        }
    }
    Ok(())
}

/// Cópia instantânea de um documento para a recuperação. Barata de criar (a rope é
/// compartilhada); a gravação, cara, roda em segundo plano e não toca no documento.
#[derive(Clone)]
pub struct RecoverySnapshot {
    rope: Rope,
    bom: bool,
    untitled: bool,
    target: PathBuf,
    disk: DiskState,
    saved: Rope,
    saved_bom: bool,
    saved_hash: Arc<OnceLock<u64>>,
    disk_note: Option<String>,
    selection: Selection,
}

impl Document {
    /// Cópia instantânea para a recuperação após falha (D2).
    pub fn recovery_snapshot(&self) -> RecoverySnapshot {
        RecoverySnapshot {
            rope: self.rope.clone(),
            bom: self.bom,
            untitled: self.is_untitled(),
            target: self.info_path(),
            disk: self.disk,
            saved: self.snapshot.clone(),
            saved_bom: self.snapshot_bom,
            saved_hash: self.saved_hash.clone(),
            disk_note: self.disk_note.clone(),
            selection: self.selection(),
        }
    }
}

struct Header {
    flags: u32,
    disk: DiskState,
    saved_hash: u64,
    /// O disco já não conferia (nota do documento): não comparar na recuperação.
    disk_known: bool,
    selection: Selection,
    created_ms: u64,
    payload_len: u64,
    id: String,
    target: PathBuf,
    label: String,
}

fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn put_u64(out: &mut Vec<u8>, v: u64) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn put_bytes(out: &mut Vec<u8>, b: &[u8]) {
    put_u32(out, b.len() as u32);
    out.extend_from_slice(b);
}

impl Header {
    fn encode(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(128 + self.target.as_os_str().len() + self.label.len());
        put_u32(&mut out, self.flags);
        put_u64(&mut out, self.disk.dev);
        put_u64(&mut out, self.disk.ino);
        put_u64(&mut out, self.disk.size);
        put_u64(&mut out, self.saved_hash);
        put_u32(&mut out, self.disk_known as u32);
        put_u64(&mut out, self.selection.anchor);
        put_u64(&mut out, self.selection.head);
        put_u64(&mut out, self.created_ms);
        put_u64(&mut out, self.payload_len);
        put_bytes(&mut out, self.id.as_bytes());
        put_bytes(&mut out, self.target.as_os_str().as_bytes());
        put_bytes(&mut out, self.label.as_bytes());
        out
    }

    fn decode(b: &[u8]) -> Result<Header, RecoveryError> {
        let mut r = Reader { b, pos: 0 };
        let flags = r.u32()?;
        let disk = DiskState { dev: r.u64()?, ino: r.u64()?, size: r.u64()? };
        let saved_hash = r.u64()?;
        let disk_known = r.u32()? != 0;
        let selection = Selection { anchor: r.u64()?, head: r.u64()? };
        let created_ms = r.u64()?;
        let payload_len = r.u64()?;
        let id = String::from_utf8(r.bytes()?.to_vec()).map_err(|_| corrupt("identificador inválido"))?;
        let target = PathBuf::from(std::ffi::OsString::from_vec(r.bytes()?.to_vec()));
        let label = String::from_utf8(r.bytes()?.to_vec()).map_err(|_| corrupt("rótulo inválido"))?;
        if r.pos != b.len() {
            return Err(corrupt("cabeçalho com bytes a mais"));
        }
        Ok(Header { flags, disk, saved_hash, disk_known, selection, created_ms, payload_len, id, target, label })
    }
}

fn corrupt(reason: &str) -> RecoveryError {
    RecoveryError::Corrupt { reason: reason.into() }
}

struct Reader<'a> {
    b: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], RecoveryError> {
        let end = self.pos.checked_add(n).filter(|&e| e <= self.b.len()).ok_or_else(|| corrupt("cabeçalho incompleto"))?;
        let s = &self.b[self.pos..end];
        self.pos = end;
        Ok(s)
    }
    fn u32(&mut self) -> Result<u32, RecoveryError> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    fn u64(&mut self) -> Result<u64, RecoveryError> {
        Ok(u64::from_le_bytes(self.take(8)?.try_into().unwrap()))
    }
    fn bytes(&mut self) -> Result<&'a [u8], RecoveryError> {
        let n = self.u32()? as usize;
        self.take(n)
    }
}

fn temp_path(dir: &Path, id: &str) -> PathBuf {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    dir.join(format!(".{id}.{}-{nanos}-{n}.tmp", std::process::id()))
}

/// Temporário de uma gravação de recuperação interrompida? (Removível com segurança:
/// nunca é a cópia válida.)
pub fn is_recovery_temp(name: &str) -> bool {
    name.starts_with('.') && name.ends_with(".tmp")
}

impl RecoverySnapshot {
    /// Grava a cópia em `dir` (ver as regras do módulo). `label` é guardado e devolvido
    /// na recuperação (o app guarda o nome "Sem título N").
    pub fn write(&self, dir: &Path, id: &str, label: &str) -> Result<PathBuf, RecoveryError> {
        self.write_with(&RealSys, dir, id, label)
    }

    /// Como `write`, com as operações de sistema de `sys` (falhas injetadas nos testes).
    pub fn write_with(&self, sys: &dyn Sys, dir: &Path, id: &str, label: &str) -> Result<PathBuf, RecoveryError> {
        let dest = recovery_path(dir, id)?;
        prepare_recovery_dir(dir)?;
        if fs::symlink_metadata(&dest).is_ok_and(|m| !m.is_file()) {
            return Err(RecoveryError::Unsafe { reason: "o destino da cópia de recuperação não é um arquivo comum".into() });
        }
        let disk_known = !self.untitled && self.disk_note.is_none();
        let saved_hash = if disk_known { *self.saved_hash.get_or_init(|| content_hash(self.saved_bom, &self.saved)) } else { 0 };
        let header = Header {
            flags: if self.bom { FLAG_BOM } else { 0 } | if self.untitled { FLAG_UNTITLED } else { 0 },
            disk: self.disk,
            saved_hash,
            disk_known,
            selection: self.selection,
            created_ms: std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0),
            payload_len: self.rope.byte_len() as u64,
            id: id.to_string(),
            target: self.target.clone(),
            label: label.to_string(),
        }
        .encode();

        let tmp = temp_path(dir, id);
        let mut file = OpenOptions::new().write(true).create_new(true).mode(0o600).custom_flags(O_NOFOLLOW).open(&tmp).map_err(io_error)?;
        let result = self.write_body(sys, &mut file, &header, &tmp, &dest, dir);
        if result.is_err() {
            drop(file);
            let _ = fs::remove_file(&tmp);
        }
        result.map(|()| dest)
    }

    fn write_body(&self, sys: &dyn Sys, file: &mut File, header: &[u8], tmp: &Path, dest: &Path, dir: &Path) -> Result<(), RecoveryError> {
        let mut buf = Vec::with_capacity(BLOCK);
        buf.extend_from_slice(MAGIC);
        put_u32(&mut buf, VERSION);
        put_u32(&mut buf, header.len() as u32);
        buf.extend_from_slice(header);
        let mut hh = Fnv::new();
        hh.update(header);
        put_u64(&mut buf, hh.finish());
        let mut ph = Fnv::new();
        for chunk in self.rope.chunks() {
            ph.update(chunk.as_bytes());
            buf.extend_from_slice(chunk.as_bytes());
            if buf.len() >= BLOCK {
                sys.write_all(file, &buf).map_err(io_error)?;
                buf.clear();
            }
        }
        put_u64(&mut buf, ph.finish());
        buf.extend_from_slice(TRAILER);
        sys.write_all(file, &buf).map_err(io_error)?;
        match sys.full_fsync(file) {
            Ok(()) => {}
            Err(FullSyncError::Unsupported) => sys.fsync(file).map_err(io_error)?,
            Err(FullSyncError::Failed(e)) => return Err(io_error(e)),
        }
        // Só aqui a cópia anterior é substituída, já pela nova completa e sincronizada.
        sys.rename(tmp, dest).map_err(io_error)?;
        // A troca aconteceu; sem o `fsync` da pasta a durabilidade é menor, mas a cópia
        // anterior já não existe: não há o que desfazer.
        let _ = sys.fsync_dir(dir);
        Ok(())
    }
}

/// Documento lido de uma cópia de recuperação.
pub struct RecoveredDocument {
    pub document: Document,
    pub id: String,
    pub label: String,
    pub untitled: bool,
    /// Arquivo do documento (vazio se sem título).
    pub target: PathBuf,
    pub created_ms: u64,
    /// O arquivo em disco já não é o que o documento tinha aberto: salvar recusa e
    /// oferece "Salvar como…" (nada é sobrescrito sem escolha explícita).
    pub original_changed: bool,
}

/// Lê e valida a cópia de recuperação em `path`. O documento devolvido tem o texto
/// recuperado byte a byte e fica com alterações não salvas. Nada é gravado.
pub fn read_recovery(path: &Path) -> Result<RecoveredDocument, RecoveryError> {
    let mut file = OpenOptions::new().read(true).custom_flags(O_NOFOLLOW).open(path).map_err(|e| {
        if e.raw_os_error() == Some(62) {
            RecoveryError::Unsafe { reason: "a cópia de recuperação é um link simbólico".into() } // ELOOP
        } else {
            io_error(e)
        }
    })?;
    let meta = file.metadata().map_err(io_error)?;
    if !meta.is_file() {
        return Err(RecoveryError::Unsafe { reason: "a cópia de recuperação não é um arquivo comum".into() });
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.read_to_end(&mut bytes).map_err(io_error)?;

    let mut r = Reader { b: &bytes, pos: 0 };
    if r.take(8).map_err(|_| corrupt("arquivo incompleto"))? != MAGIC {
        return Err(corrupt("não é uma cópia de recuperação do Puga"));
    }
    if r.u32()? != VERSION {
        return Err(corrupt("versão de formato desconhecida"));
    }
    let header_len = r.u32()? as usize;
    if header_len > MAX_HEADER {
        return Err(corrupt("cabeçalho grande demais"));
    }
    let header_bytes = r.take(header_len)?;
    let mut hh = Fnv::new();
    hh.update(header_bytes);
    if r.u64()? != hh.finish() {
        return Err(corrupt("cabeçalho danificado"));
    }
    let h = Header::decode(header_bytes)?;
    let expected_rest = h.payload_len.checked_add(16).ok_or_else(|| corrupt("tamanho inválido"))?;
    if (bytes.len() - r.pos) as u64 != expected_rest {
        return Err(corrupt("gravação incompleta ou tamanho inconsistente"));
    }
    let payload = r.take(h.payload_len as usize)?;
    let payload_hash = r.u64()?;
    if r.take(8)? != TRAILER {
        return Err(corrupt("marca final ausente"));
    }
    let mut ph = Fnv::new();
    ph.update(payload);
    if payload_hash != ph.finish() {
        return Err(corrupt("conteúdo danificado"));
    }
    // Associação: o identificador do cabeçalho tem de ser o do nome do arquivo.
    check_id(&h.id).map_err(|_| corrupt("identificador inválido"))?;
    let stem = path.file_name().and_then(|n| n.to_str()).and_then(|n| n.strip_suffix(&format!(".{RECOVERY_EXTENSION}")));
    if stem != Some(h.id.as_str()) {
        return Err(corrupt("o identificador não corresponde ao nome do arquivo"));
    }
    let text = std::str::from_utf8(payload).map_err(|_| corrupt("conteúdo não é UTF-8"))?;

    let untitled = h.flags & FLAG_UNTITLED != 0;
    let bom = h.flags & FLAG_BOM != 0;
    let rope = Rope::from(text);
    let mut doc = if untitled { Document::new_untitled() } else { Document::new_untitled_at(h.target.clone()) };
    doc.rope = rope;
    doc.endings.set(None);
    doc.bom = bom;
    let mut original_changed = false;
    if !untitled {
        match disk_matches(&h) {
            Some((saved, saved_bom)) => {
                doc.snapshot = saved;
                doc.snapshot_bom = saved_bom;
                doc.disk = h.disk;
            }
            None => {
                original_changed = true;
                doc.disk_note = Some("o arquivo em disco mudou depois da cópia de recuperação".into());
            }
        }
    }
    doc.edit.mark_unsaved();
    let len = doc.rope.byte_len() as u64;
    let sel = h.selection;
    let valid = |o: u64| o <= len && doc.rope.is_char_boundary(o as usize);
    if valid(sel.anchor) && valid(sel.head) {
        let _ = doc.set_selection(sel.anchor, sel.head);
    }
    Ok(RecoveredDocument { document: doc, id: h.id, label: h.label, untitled, target: h.target, created_ms: h.created_ms, original_changed })
}

/// O arquivo em disco é o mesmo (identidade, tamanho, hash) que o documento conhecia?
/// Devolve o conteúdo conhecido (para a verificação ao salvar).
fn disk_matches(h: &Header) -> Option<(Rope, bool)> {
    if !h.disk_known {
        return None;
    }
    let (bytes, meta) = crate::document::read_regular(&h.target).ok()?;
    if meta.dev() != h.disk.dev || meta.ino() != h.disk.ino || bytes.len() as u64 != h.disk.size {
        return None;
    }
    let mut f = Fnv::new();
    f.update(&bytes);
    if f.finish() != h.saved_hash {
        return None;
    }
    let bom = bytes.starts_with(UTF8_BOM);
    let s = std::str::from_utf8(&bytes[if bom { UTF8_BOM.len() } else { 0 }..]).ok()?;
    Some((Rope::from(s), bom))
}
