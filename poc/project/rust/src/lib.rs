//! Bloco 8, P0: listagem de pastas no núcleo (código descartável de medição).
//!
//! Três formas de listar uma pasta, para comparar com o `FileManager` do Swift:
//! - `readdir`: `std::fs::read_dir` (nome, tipo e inode vêm do próprio `readdir`, sem `stat`);
//! - `readdir_lstat`: o mesmo, mais um `lstat` por entrada (tamanho e data);
//! - `bulk`: `getattrlistbulk` sobre um descritor da pasta (nome, tipo, identificador, data
//!   e tamanho num único pedido por lote), aberto com `openat` relativo ao pai, sem seguir
//!   links (`O_NOFOLLOW`) e sem vazar para processos filhos (`O_CLOEXEC`).
//!
//! As funções do sistema são declaradas diretamente, como em `core/src/sys.rs`.

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirEntryExt, MetadataExt};
use std::path::Path;

const O_RDONLY: c_int = 0;
const O_NOFOLLOW: c_int = 0x100;
const O_DIRECTORY: c_int = 0x0010_0000;
const O_CLOEXEC: c_int = 0x0100_0000;
const AT_FDCWD: c_int = -2;

const ATTR_BIT_MAP_COUNT: u16 = 5;
const ATTR_CMN_NAME: u32 = 0x0000_0001;
const ATTR_CMN_OBJTYPE: u32 = 0x0000_0008;
const ATTR_CMN_MODTIME: u32 = 0x0000_0400;
const ATTR_CMN_FILEID: u32 = 0x0200_0000;
const ATTR_CMN_ERROR: u32 = 0x2000_0000;
const ATTR_CMN_RETURNED_ATTRS: u32 = 0x8000_0000;
const ATTR_FILE_DATALENGTH: u32 = 0x0000_0200;

const VREG: u32 = 1;
const VDIR: u32 = 2;
const VLNK: u32 = 5;

#[repr(C)]
struct AttrList {
    bitmapcount: u16,
    reserved: u16,
    commonattr: u32,
    volattr: u32,
    dirattr: u32,
    fileattr: u32,
    forkattr: u32,
}

unsafe extern "C" {
    fn openat(fd: c_int, path: *const c_char, flags: c_int, ...) -> c_int;
    fn close(fd: c_int) -> c_int;
    fn fdopendir(fd: c_int) -> *mut c_void;
    fn readdir(dir: *mut c_void) -> *mut Dirent;
    fn closedir(dir: *mut c_void) -> c_int;
    fn getattrlistbulk(dirfd: c_int, al: *mut AttrList, buf: *mut c_void, size: usize, options: u64) -> c_int;
}

/// `struct dirent` do macOS com inode de 64 bits (padrão no arm64).
#[repr(C)]
pub struct Dirent {
    d_ino: u64,
    d_seekoff: u64,
    d_reclen: u16,
    d_namlen: u16,
    d_type: u8,
    d_name: [c_char; 1024],
}

const DT_DIR: u8 = 4;
const DT_REG: u8 = 8;
const DT_LNK: u8 = 10;
const DT_UNKNOWN: u8 = 0;

/// `readdir` sobre um descritor (`openat` + `fdopendir`): nome, tipo e identificador sem
/// `stat`. O descritor é consumido (fechado por `closedir`).
pub fn list_fdopendir(fd: c_int) -> io::Result<Vec<Entry>> {
    // SAFETY: `fd` é uma pasta aberta; `fdopendir` passa a ser dono dele.
    let dir = unsafe { fdopendir(fd) };
    if dir.is_null() {
        let e = io::Error::last_os_error();
        close_fd(fd);
        return Err(e);
    }
    let mut out = Vec::new();
    loop {
        // SAFETY: `dir` válido até `closedir`; o ponteiro devolvido vale até a próxima chamada.
        let d = unsafe { readdir(dir) };
        if d.is_null() {
            break;
        }
        // SAFETY: entrada válida (acima).
        let d = unsafe { &*d };
        let name: &[u8] = unsafe { std::slice::from_raw_parts(d.d_name.as_ptr().cast(), d.d_namlen as usize) };
        if name == b"." || name == b".." {
            continue;
        }
        let kind = match d.d_type {
            DT_REG => Kind::File,
            DT_DIR => Kind::Dir,
            DT_LNK => Kind::Link,
            DT_UNKNOWN => Kind::Error,
            _ => Kind::Other,
        };
        out.push(Entry { name: name.to_vec(), kind, id: d.d_ino, size: 0, mtime: 0 });
    }
    // SAFETY: fecha o `DIR` (e o descritor).
    unsafe { closedir(dir) };
    Ok(out)
}

/// Tipo da entrada. `Error` é uma entrada que existe mas cujos atributos não puderam ser
/// lidos: nunca vira "ausente".
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum Kind {
    File = 0,
    Dir = 1,
    Link = 2,
    Other = 3,
    Error = 4,
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Entry {
    pub name: Vec<u8>,
    pub kind: Kind,
    /// Identificador do arquivo no volume (inode no APFS).
    pub id: u64,
    pub size: u64,
    pub mtime: i64,
}

fn kind_of(ft: std::fs::FileType) -> Kind {
    if ft.is_symlink() {
        Kind::Link
    } else if ft.is_dir() {
        Kind::Dir
    } else if ft.is_file() {
        Kind::File
    } else {
        Kind::Other
    }
}

/// `read_dir` simples: nome, tipo e inode, sem `stat`.
pub fn list_readdir(path: &Path) -> io::Result<Vec<Entry>> {
    let mut out = Vec::new();
    for e in std::fs::read_dir(path)? {
        let e = e?;
        let kind = match e.file_type() {
            Ok(ft) => kind_of(ft),
            Err(_) => Kind::Error,
        };
        out.push(Entry { name: e.file_name().as_bytes().to_vec(), kind, id: e.ino(), size: 0, mtime: 0 });
    }
    Ok(out)
}

/// `read_dir` mais um `lstat` por entrada (tamanho e data de modificação).
pub fn list_readdir_lstat(path: &Path) -> io::Result<Vec<Entry>> {
    let mut out = Vec::new();
    for e in std::fs::read_dir(path)? {
        let e = e?;
        let name = e.file_name().as_bytes().to_vec();
        match std::fs::symlink_metadata(e.path()) {
            Ok(m) => out.push(Entry { name, kind: kind_of(m.file_type()), id: m.ino(), size: m.size(), mtime: m.mtime() }),
            Err(_) => out.push(Entry { name, kind: Kind::Error, id: e.ino(), size: 0, mtime: 0 }),
        }
    }
    Ok(out)
}

/// Abre uma pasta para listar, relativa a `parent` (ou ao diretório atual com `AT_FDCWD`),
/// sem seguir link simbólico no último componente e com `O_CLOEXEC`.
pub fn open_dir_at(parent: c_int, name: &CStr) -> io::Result<c_int> {
    // SAFETY: `name` termina em NUL; `openat` não guarda o ponteiro.
    let fd = unsafe { openat(parent, name.as_ptr(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) };
    if fd < 0 { Err(io::Error::last_os_error()) } else { Ok(fd) }
}

pub fn open_dir(path: &Path) -> io::Result<c_int> {
    let c = CString::new(path.as_os_str().as_bytes()).map_err(|_| io::Error::from(io::ErrorKind::InvalidInput))?;
    open_dir_at(AT_FDCWD, &c)
}

pub fn close_fd(fd: c_int) {
    // SAFETY: descritor aberto por esta biblioteca.
    unsafe { close(fd) };
}

fn rd_u32(b: &[u8], at: usize) -> u32 {
    u32::from_ne_bytes(b[at..at + 4].try_into().unwrap())
}
fn rd_i32(b: &[u8], at: usize) -> i32 {
    i32::from_ne_bytes(b[at..at + 4].try_into().unwrap())
}
fn rd_u64(b: &[u8], at: usize) -> u64 {
    u64::from_ne_bytes(b[at..at + 8].try_into().unwrap())
}
fn rd_i64(b: &[u8], at: usize) -> i64 {
    i64::from_ne_bytes(b[at..at + 8].try_into().unwrap())
}

/// `getattrlistbulk` sobre um descritor de pasta já aberto. `buf_size` controla quantas
/// entradas vêm por chamada.
pub fn list_bulk_fd(fd: c_int, buf_size: usize) -> io::Result<Vec<Entry>> {
    list_bulk_fd_attrs(fd, buf_size, true)
}

/// Como [`list_bulk_fd`]; com `meta = false`, pede só nome, tipo e identificador.
pub fn list_bulk_fd_attrs(fd: c_int, buf_size: usize, meta: bool) -> io::Result<Vec<Entry>> {
    let mut al = AttrList {
        bitmapcount: ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_ERROR | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID
            | if meta { ATTR_CMN_MODTIME } else { 0 },
        volattr: 0,
        dirattr: 0,
        fileattr: if meta { ATTR_FILE_DATALENGTH } else { 0 },
        forkattr: 0,
    };
    let mut buf = vec![0u8; buf_size];
    let mut out = Vec::new();
    loop {
        // SAFETY: buffer e estrutura válidos durante a chamada.
        let n = unsafe { getattrlistbulk(fd, &mut al, buf.as_mut_ptr().cast(), buf.len(), 0) };
        if n < 0 {
            return Err(io::Error::last_os_error());
        }
        if n == 0 {
            break;
        }
        let mut start = 0usize;
        for _ in 0..n {
            let len = rd_u32(&buf, start) as usize;
            let mut f = start + 4;
            let ret_common = rd_u32(&buf, f);
            let ret_file = rd_u32(&buf, f + 12);
            f += 20;
            let mut err = 0u32;
            if ret_common & ATTR_CMN_ERROR != 0 {
                err = rd_u32(&buf, f);
                f += 4;
            }
            let mut name = Vec::new();
            if ret_common & ATTR_CMN_NAME != 0 {
                let off = rd_i32(&buf, f);
                let nlen = rd_u32(&buf, f + 4) as usize;
                let s = (f as isize + off as isize) as usize;
                // O comprimento inclui o NUL final.
                name.extend_from_slice(&buf[s..s + nlen.saturating_sub(1)]);
                f += 8;
            }
            let mut e = Entry { name, kind: Kind::Error, id: 0, size: 0, mtime: 0 };
            if err == 0 {
                if ret_common & ATTR_CMN_OBJTYPE != 0 {
                    e.kind = match rd_u32(&buf, f) {
                        VREG => Kind::File,
                        VDIR => Kind::Dir,
                        VLNK => Kind::Link,
                        _ => Kind::Other,
                    };
                    f += 4;
                }
                if ret_common & ATTR_CMN_MODTIME != 0 {
                    e.mtime = rd_i64(&buf, f);
                    f += 16;
                }
                if ret_common & ATTR_CMN_FILEID != 0 {
                    e.id = rd_u64(&buf, f);
                    f += 8;
                }
                if ret_file & ATTR_FILE_DATALENGTH != 0 {
                    e.size = rd_u64(&buf, f);
                }
            }
            out.push(e);
            start += len;
        }
    }
    Ok(out)
}

pub fn list_bulk(path: &Path, buf_size: usize) -> io::Result<Vec<Entry>> {
    list_bulk_attrs(path, buf_size, true)
}

pub fn list_bulk_attrs(path: &Path, buf_size: usize, meta: bool) -> io::Result<Vec<Entry>> {
    let fd = open_dir(path)?;
    let r = list_bulk_fd_attrs(fd, buf_size, meta);
    close_fd(fd);
    r
}

/// Percurso completo por descritores (`openat` relativo ao pai, sem seguir links).
/// Devolve (pastas, entradas, erros).
pub fn walk_bulk(root: &Path) -> io::Result<(usize, usize, usize)> {
    let fd = open_dir(root)?;
    let mut stack = vec![fd];
    let (mut dirs, mut entries, mut errors) = (0, 0, 0);
    while let Some(fd) = stack.pop() {
        dirs += 1;
        match list_bulk_fd(fd, 64 * 1024) {
            Ok(list) => {
                for e in list {
                    entries += 1;
                    match e.kind {
                        Kind::Dir => {
                            let c = CString::new(e.name).unwrap();
                            match open_dir_at(fd, &c) {
                                Ok(child) => stack.push(child),
                                Err(_) => errors += 1,
                            }
                        }
                        Kind::Error => errors += 1,
                        _ => {}
                    }
                }
            }
            Err(_) => errors += 1,
        }
        close_fd(fd);
    }
    Ok((dirs, entries, errors))
}

/// Percurso completo com `read_dir` (por caminho).
pub fn walk_readdir(root: &Path) -> io::Result<(usize, usize, usize)> {
    let mut stack = vec![root.to_path_buf()];
    let (mut dirs, mut entries, mut errors) = (0, 0, 0);
    while let Some(p) = stack.pop() {
        dirs += 1;
        match std::fs::read_dir(&p) {
            Ok(rd) => {
                for e in rd {
                    let Ok(e) = e else {
                        errors += 1;
                        continue;
                    };
                    entries += 1;
                    if e.file_type().map(|t| t.is_dir()).unwrap_or(false) {
                        stack.push(e.path());
                    }
                }
            }
            Err(_) => errors += 1,
        }
    }
    Ok((dirs, entries, errors))
}

/// Empacota as entradas para a fronteira (ADR 0002: dados empacotados): por entrada,
/// tipo (u8), identificador (u64), tamanho (u64), data (i64), tamanho do nome (u32), nome.
pub fn pack(entries: &[Entry]) -> Vec<u8> {
    let total: usize = entries.iter().map(|e| 29 + e.name.len()).sum();
    let mut out = Vec::with_capacity(total + 4);
    out.extend_from_slice(&(entries.len() as u32).to_le_bytes());
    for e in entries {
        out.push(e.kind as u8);
        out.extend_from_slice(&e.id.to_le_bytes());
        out.extend_from_slice(&e.size.to_le_bytes());
        out.extend_from_slice(&e.mtime.to_le_bytes());
        out.extend_from_slice(&(e.name.len() as u32).to_le_bytes());
        out.extend_from_slice(&e.name);
    }
    out
}

/// Fronteira C mínima para a medição Rust → Swift (a do produto é UniFFI com bytes).
/// Devolve o buffer empacotado; `err` recebe o errno (0 se deu certo).
///
/// # Safety
/// `path` termina em NUL; `len` e `err` apontam para memória válida.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn p0_list_packed(path: *const c_char, len: *mut usize, err: *mut i32) -> *mut u8 {
    // SAFETY: contrato acima.
    let p = unsafe { CStr::from_ptr(path) };
    let path = Path::new(std::ffi::OsStr::from_bytes(p.to_bytes()));
    match list_bulk(path, 64 * 1024) {
        Ok(list) => {
            let mut v = pack(&list).into_boxed_slice();
            unsafe {
                *len = v.len();
                *err = 0;
            }
            let ptr = v.as_mut_ptr();
            std::mem::forget(v);
            ptr
        }
        Err(e) => {
            unsafe {
                *len = 0;
                *err = e.raw_os_error().unwrap_or(-1);
            }
            std::ptr::null_mut()
        }
    }
}

/// # Safety
/// `ptr` e `len` vieram de `p0_list_packed`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn p0_free(ptr: *mut u8, len: usize) {
    if !ptr.is_null() {
        // SAFETY: devolve a caixa criada em `p0_list_packed`.
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) });
    }
}
