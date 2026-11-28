//! Chamadas ao sistema do módulo de projeto (ADR 0006, T1 e T6). Todo o `unsafe` do
//! projeto fica aqui; as funções do macOS são declaradas diretamente, sem crate de
//! terceiros (bloco 1, B4). Só arm64 (o app é compilado para `arm64-apple-macosx15.0`),
//! onde `fstatat`, `readdir` e `fstatfs` já usam as estruturas de 64 bits.

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};

pub(crate) const O_RDONLY: c_int = 0x0000;
pub(crate) const O_NONBLOCK: c_int = 0x0004;
pub(crate) const O_NOFOLLOW: c_int = 0x0100;
pub(crate) const O_EVTONLY: c_int = 0x8000;
pub(crate) const O_DIRECTORY: c_int = 0x0010_0000;
pub(crate) const O_CLOEXEC: c_int = 0x0100_0000;
const F_GETPATH: c_int = 50;
const MAXPATHLEN: usize = 1024;
const AT_SYMLINK_NOFOLLOW: c_int = 0x0020;

pub(crate) const ENOENT: i32 = 2;
pub(crate) const ENXIO: i32 = 6;
pub(crate) const EBADF: i32 = 9;
pub(crate) const EACCES: i32 = 13;
pub(crate) const ENOTDIR: i32 = 20;
pub(crate) const EPERM: i32 = 1;
pub(crate) const ELOOP: i32 = 62;
pub(crate) const EIO: i32 = 5;
pub(crate) const ENODEV: i32 = 19;

const DT_UNKNOWN: u8 = 0;
const DT_DIR: u8 = 4;
const DT_REG: u8 = 8;
const DT_LNK: u8 = 10;
const S_IFMT: u16 = 0o170000;
const S_IFDIR: u16 = 0o040000;
const S_IFREG: u16 = 0o100000;
const S_IFLNK: u16 = 0o120000;

const ATTR_BIT_MAP_COUNT: u16 = 5;
const ATTR_CMN_CRTIME: u32 = 0x0000_0200;
const ATTR_CMN_FILEID: u32 = 0x0200_0000;
const ATTR_VOL_INFO: u32 = 0x8000_0000;
const ATTR_VOL_UUID: u32 = 0x0004_0000;
const ATTR_VOL_CAPABILITIES: u32 = 0x0002_0000;
const VOL_CAP_FMT_CASE_SENSITIVE: u32 = 0x0000_0100;
const PC_CASE_SENSITIVE: c_int = 11;
const RLIMIT_NOFILE: c_int = 8;

/// Tamanho de `struct stat` (64 bits) e de `struct statfs` (64 bits) no macOS arm64. Só
/// os campos lidos abaixo importam: `st_mode` (deslocamento 4), `st_ino` (8) e
/// `f_mntonname` (88).
const STAT_SIZE: usize = 144;
const STATFS_SIZE: usize = 2168;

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

#[repr(C)]
struct Dirent {
    ino: u64,
    seekoff: u64,
    reclen: u16,
    namlen: u16,
    kind: u8,
    name: [c_char; 1024],
}

#[repr(C)]
struct Rlimit {
    cur: u64,
    max: u64,
}

unsafe extern "C" {
    fn open(path: *const c_char, flags: c_int, ...) -> c_int;
    fn openat(fd: c_int, path: *const c_char, flags: c_int, ...) -> c_int;
    fn fcntl(fd: c_int, cmd: c_int, ...) -> c_int;
    fn dup(fd: c_int) -> c_int;
    fn fdopendir(fd: c_int) -> *mut c_void;
    fn readdir(dir: *mut c_void) -> *mut Dirent;
    fn closedir(dir: *mut c_void) -> c_int;
    fn fstatat(fd: c_int, path: *const c_char, buf: *mut c_void, flags: c_int) -> c_int;
    fn fstat(fd: c_int, buf: *mut c_void) -> c_int;
    fn fpathconf(fd: c_int, name: c_int) -> std::ffi::c_long;
    fn fstatfs(fd: c_int, buf: *mut c_void) -> c_int;
    fn fgetattrlist(fd: c_int, list: *mut AttrList, buf: *mut c_void, size: usize, options: u32) -> c_int;
    fn getrlimit(resource: c_int, rl: *mut Rlimit) -> c_int;
    fn sysctlbyname(name: *const c_char, old: *mut c_void, oldlen: *mut usize, new: *const c_void, newlen: usize) -> c_int;
    fn __error() -> *mut c_int;
}

fn errno() -> i32 {
    // SAFETY: __error devolve o endereço do errno da thread atual.
    unsafe { *__error() }
}

fn set_errno(v: i32) {
    // SAFETY: idem; escrita no errno da thread atual.
    unsafe { *__error() = v }
}

fn cstr(bytes: &[u8]) -> io::Result<CString> {
    CString::new(bytes).map_err(|_| io::Error::from(io::ErrorKind::InvalidInput))
}

fn owned(fd: c_int) -> io::Result<OwnedFd> {
    if fd < 0 {
        Err(io::Error::last_os_error())
    } else {
        // SAFETY: descritor recém-aberto, sem outro dono.
        Ok(unsafe { OwnedFd::from_raw_fd(fd) })
    }
}

/// `open(2)` de um caminho absoluto em bytes.
pub(crate) fn open_path(path: &[u8], flags: c_int) -> io::Result<OwnedFd> {
    let c = cstr(path)?;
    // SAFETY: caminho terminado em zero; sem O_CREAT, sem modo.
    owned(unsafe { open(c.as_ptr(), flags) })
}

/// `openat(2)` de um nome (um componente, sem `/`) relativo a uma pasta aberta.
pub(crate) fn open_at(dir: &OwnedFd, name: &[u8], flags: c_int) -> io::Result<OwnedFd> {
    if name.is_empty() || name.contains(&b'/') {
        return Err(io::Error::from(io::ErrorKind::InvalidInput));
    }
    let c = cstr(name)?;
    // SAFETY: descritor válido e nome terminado em zero; sem O_CREAT.
    owned(unsafe { openat(dir.as_raw_fd(), c.as_ptr(), flags) })
}

/// `fcntl(F_GETPATH)`. **Não prova identidade:** depois de uma exclusão, devolve o
/// caminho antigo (P1, primeira entrega).
pub(crate) fn get_path(fd: &OwnedFd) -> io::Result<Vec<u8>> {
    let mut buf = vec![0u8; MAXPATHLEN];
    // SAFETY: F_GETPATH escreve no máximo MAXPATHLEN bytes, terminados em zero.
    let r = unsafe { fcntl(fd.as_raw_fd(), F_GETPATH, buf.as_mut_ptr()) };
    if r == -1 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: o kernel termina o caminho em zero dentro do buffer.
    Ok(unsafe { CStr::from_ptr(buf.as_ptr().cast()) }.to_bytes().to_vec())
}

/// Tipo de uma entrada, sem seguir links.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum EntryKind {
    Directory,
    File,
    Symlink,
    Other,
}

fn kind_from_mode(mode: u16) -> EntryKind {
    match mode & S_IFMT {
        S_IFDIR => EntryKind::Directory,
        S_IFREG => EntryKind::File,
        S_IFLNK => EntryKind::Symlink,
        _ => EntryKind::Other,
    }
}

/// Uma entrada lida pelo `readdir`: nome em bytes, tipo e identificador.
pub(crate) struct RawEntry {
    pub name: Vec<u8>,
    pub kind: EntryKind,
    pub file_id: u64,
}

/// Lê todas as entradas de uma pasta aberta (por uma cópia do descritor), sem `.` e
/// `..`. Um erro no meio da leitura vira erro: nunca devolve a parte já lida. Volumes
/// que devolvem `DT_UNKNOWN` pedem um `fstatat` por entrada, sem seguir links.
pub(crate) fn read_dir(dir: &OwnedFd) -> io::Result<Vec<RawEntry>> {
    // SAFETY: dup de um descritor válido.
    let copy = unsafe { dup(dir.as_raw_fd()) };
    if copy < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: fdopendir assume o descritor copiado; closedir o fecha.
    let d = unsafe { fdopendir(copy) };
    if d.is_null() {
        let e = io::Error::last_os_error();
        // SAFETY: o fdopendir falhou e não assumiu o descritor.
        drop(unsafe { OwnedFd::from_raw_fd(copy) });
        return Err(e);
    }
    let mut out = Vec::new();
    let result = loop {
        set_errno(0);
        // SAFETY: d é um DIR* válido até o closedir.
        let e = unsafe { readdir(d) };
        if e.is_null() {
            let err = errno();
            break if err == 0 { Ok(()) } else { Err(io::Error::from_raw_os_error(err)) };
        }
        // SAFETY: a entrada vale até a próxima chamada de readdir.
        let e = unsafe { &*e };
        let name: Vec<u8> = e.name[..e.namlen as usize].iter().map(|&c| c as u8).collect();
        if name == b"." || name == b".." {
            continue;
        }
        let kind = match e.kind {
            DT_DIR => EntryKind::Directory,
            DT_REG => EntryKind::File,
            DT_LNK => EntryKind::Symlink,
            DT_UNKNOWN => match stat_at(dir, &name) {
                Ok((mode, _)) => kind_from_mode(mode),
                Err(err) => break Err(err),
            },
            _ => EntryKind::Other,
        };
        out.push(RawEntry { name, kind, file_id: e.ino });
    };
    // SAFETY: fecha o DIR* e o descritor copiado.
    unsafe { closedir(d) };
    result.map(|()| out)
}

/// `fstatat` sem seguir links: (modo, identificador).
fn stat_at(dir: &OwnedFd, name: &[u8]) -> io::Result<(u16, u64)> {
    let c = cstr(name)?;
    let mut buf = [0u8; STAT_SIZE];
    // SAFETY: buffer do tamanho de struct stat de 64 bits.
    let r = unsafe { fstatat(dir.as_raw_fd(), c.as_ptr(), buf.as_mut_ptr().cast(), AT_SYMLINK_NOFOLLOW) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    let mode = u16::from_ne_bytes([buf[4], buf[5]]);
    let ino = u64::from_ne_bytes(buf[8..16].try_into().expect("8 bytes"));
    Ok((mode, ino))
}

/// Identificador da pasta e data de criação, pelo descritor.
pub(crate) fn common_identity(fd: &OwnedFd) -> io::Result<(u64, (i64, i64))> {
    let mut al = AttrList { bitmapcount: ATTR_BIT_MAP_COUNT, reserved: 0, commonattr: ATTR_CMN_CRTIME | ATTR_CMN_FILEID, volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0 };
    let mut buf = [0u8; 4 + 16 + 8];
    // SAFETY: buffer do tamanho dos atributos pedidos.
    let r = unsafe { fgetattrlist(fd.as_raw_fd(), &mut al, buf.as_mut_ptr().cast(), buf.len(), 0) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    // A ordem no buffer segue a dos bits: CRTIME antes de FILEID.
    let sec = i64::from_ne_bytes(buf[4..12].try_into().expect("8 bytes"));
    let nsec = i64::from_ne_bytes(buf[12..20].try_into().expect("8 bytes"));
    let file_id = u64::from_ne_bytes(buf[20..28].try_into().expect("8 bytes"));
    Ok((file_id, (sec, nsec)))
}

/// UUID do volume que contém o objeto do descritor.
pub(crate) fn volume_uuid(fd: &OwnedFd) -> io::Result<[u8; 16]> {
    let mut al = AttrList { bitmapcount: ATTR_BIT_MAP_COUNT, reserved: 0, commonattr: 0, volattr: ATTR_VOL_INFO | ATTR_VOL_UUID, dirattr: 0, fileattr: 0, forkattr: 0 };
    let mut buf = [0u8; 4 + 16];
    // SAFETY: buffer do tamanho do atributo pedido.
    let r = unsafe { fgetattrlist(fd.as_raw_fd(), &mut al, buf.as_mut_ptr().cast(), buf.len(), 0) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(buf[4..20].try_into().expect("16 bytes"))
}

/// Ponto de montagem do volume que contém o objeto do descritor.
pub(crate) fn mount_point(fd: &OwnedFd) -> io::Result<Vec<u8>> {
    let mut buf = vec![0u8; STATFS_SIZE];
    // SAFETY: buffer do tamanho de struct statfs de 64 bits.
    let r = unsafe { fstatfs(fd.as_raw_fd(), buf.as_mut_ptr().cast()) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    let field = &buf[88..88 + MAXPATHLEN];
    let end = field.iter().position(|&b| b == 0).unwrap_or(field.len());
    Ok(field[..end].to_vec())
}

/// Limite flexível de descritores do processo.
pub(crate) fn soft_nofile_limit() -> u64 {
    let mut rl = Rlimit { cur: 0, max: 0 };
    // SAFETY: estrutura de saída válida.
    if unsafe { getrlimit(RLIMIT_NOFILE, &mut rl) } != 0 {
        return 0;
    }
    rl.cur
}

/// `kern.maxfilesperproc`: o teto real por processo (o `setrlimit` aceita valores
/// acima dele sem erro, mas o kernel não passa dele; P1).
pub(crate) fn max_files_per_proc() -> Option<u64> {
    let mut v: c_int = 0;
    let mut len = std::mem::size_of::<c_int>();
    // SAFETY: leitura de um inteiro.
    let r = unsafe { sysctlbyname(c"kern.maxfilesperproc".as_ptr(), (&mut v as *mut c_int).cast(), &mut len, std::ptr::null(), 0) };
    if r == 0 && v > 0 { Some(v as u64) } else { None }
}

/// `fstat` do descritor: (dispositivo, modo).
fn fstat_raw(fd: &OwnedFd) -> io::Result<(i32, u16)> {
    let mut buf = [0u8; STAT_SIZE];
    // SAFETY: buffer do tamanho de struct stat de 64 bits.
    let r = unsafe { fstat(fd.as_raw_fd(), buf.as_mut_ptr().cast()) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    let dev = i32::from_ne_bytes(buf[0..4].try_into().expect("4 bytes"));
    let mode = u16::from_ne_bytes([buf[4], buf[5]]);
    Ok((dev, mode))
}

/// Tipo do objeto do descritor (ADR 0007, Q1: só arquivo regular).
pub(crate) fn fstat_kind(fd: &OwnedFd) -> io::Result<EntryKind> {
    fstat_raw(fd).map(|(_, mode)| kind_from_mode(mode))
}

/// Identificador do dispositivo (volume) do objeto do descritor.
pub(crate) fn device_id(fd: &OwnedFd) -> io::Result<i32> {
    fstat_raw(fd).map(|(dev, _)| dev)
}

/// `fpathconf(_PC_CASE_SENSITIVE)`: o volume diferencia maiúsculas (ADR 0007, Q3).
pub(crate) fn pathconf_case_sensitive(fd: &OwnedFd) -> io::Result<bool> {
    set_errno(0);
    // SAFETY: consulta sem efeito colateral sobre um descritor válido.
    let r = unsafe { fpathconf(fd.as_raw_fd(), PC_CASE_SENSITIVE) };
    if r == -1 {
        let e = errno();
        return Err(if e == 0 { io::Error::from(io::ErrorKind::Unsupported) } else { io::Error::from_raw_os_error(e) });
    }
    Ok(r != 0)
}

/// Capacidade `VOL_CAP_FMT_CASE_SENSITIVE` do volume, por `fgetattrlist` (ADR 0007, Q3,
/// segunda consulta). Só vale se o volume declarar a capacidade como conhecida.
pub(crate) fn volume_case_sensitive(fd: &OwnedFd) -> io::Result<bool> {
    let mut al = AttrList { bitmapcount: ATTR_BIT_MAP_COUNT, reserved: 0, commonattr: 0, volattr: ATTR_VOL_INFO | ATTR_VOL_CAPABILITIES, dirattr: 0, fileattr: 0, forkattr: 0 };
    // Comprimento (4) + vol_capabilities_attr_t (capabilities[4] e valid[4], 32 bytes).
    let mut buf = [0u8; 4 + 32];
    // SAFETY: buffer do tamanho do atributo pedido.
    let r = unsafe { fgetattrlist(fd.as_raw_fd(), &mut al, buf.as_mut_ptr().cast(), buf.len(), 0) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    // Índice 0 (formato) de capabilities (deslocamento 4) e de valid (deslocamento 20).
    let caps = u32::from_ne_bytes(buf[4..8].try_into().expect("4 bytes"));
    let valid = u32::from_ne_bytes(buf[20..24].try_into().expect("4 bytes"));
    if valid & VOL_CAP_FMT_CASE_SENSITIVE == 0 {
        return Err(io::Error::from(io::ErrorKind::Unsupported));
    }
    Ok(caps & VOL_CAP_FMT_CASE_SENSITIVE != 0)
}
