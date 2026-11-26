//! Chamadas ao sistema do macOS, declaradas diretamente (sem crate de terceiros), como
//! em `core/src/sys.rs`. Todo o `unsafe` do experimento fica neste módulo.

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};

pub const O_RDONLY: c_int = 0x0000;
pub const O_NOFOLLOW: c_int = 0x0100;
pub const O_EVTONLY: c_int = 0x8000;
pub const O_DIRECTORY: c_int = 0x0010_0000;
pub const O_CLOEXEC: c_int = 0x0100_0000;
const F_GETPATH: c_int = 50;
const MAXPATHLEN: usize = 1024;

pub const EVFILT_VNODE: i16 = -4;
pub const EV_ADD: u16 = 0x0001;
pub const EV_CLEAR: u16 = 0x0020;
pub const NOTE_DELETE: u32 = 0x01;
pub const NOTE_WRITE: u32 = 0x02;
pub const NOTE_EXTEND: u32 = 0x04;
pub const NOTE_ATTRIB: u32 = 0x08;
pub const NOTE_LINK: u32 = 0x10;
pub const NOTE_RENAME: u32 = 0x20;
pub const NOTE_REVOKE: u32 = 0x40;

pub const ENOENT: i32 = 2;
pub const ENXIO: i32 = 6;
pub const EBADF: i32 = 9;
pub const EMFILE: i32 = 24;
pub const ENOTDIR: i32 = 20;
pub const ELOOP: i32 = 62;

const ATTR_BIT_MAP_COUNT: u16 = 5;
const ATTR_CMN_CRTIME: u32 = 0x0000_0200;
const ATTR_CMN_FILEID: u32 = 0x0200_0000;
const ATTR_VOL_INFO: u32 = 0x8000_0000;
const ATTR_VOL_UUID: u32 = 0x0004_0000;
const RLIMIT_NOFILE: c_int = 8;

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
#[derive(Clone, Copy)]
pub struct KEvent {
    pub ident: usize,
    pub filter: i16,
    pub flags: u16,
    pub fflags: u32,
    pub data: isize,
    pub udata: *mut c_void,
}

#[repr(C)]
struct Timespec {
    sec: i64,
    nsec: i64,
}

#[repr(C)]
struct Rlimit {
    cur: u64,
    max: u64,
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

unsafe extern "C" {
    fn open(path: *const c_char, flags: c_int, ...) -> c_int;
    fn openat(fd: c_int, path: *const c_char, flags: c_int, ...) -> c_int;
    fn fcntl(fd: c_int, cmd: c_int, ...) -> c_int;
    fn dup(fd: c_int) -> c_int;
    fn kqueue() -> c_int;
    fn kevent(kq: c_int, changes: *const KEvent, nchanges: c_int, events: *mut KEvent, nevents: c_int, timeout: *const Timespec) -> c_int;
    fn fgetattrlist(fd: c_int, list: *mut AttrList, buf: *mut c_void, size: usize, options: u32) -> c_int;
    fn fdopendir(fd: c_int) -> *mut c_void;
    fn readdir(dir: *mut c_void) -> *mut Dirent;
    fn closedir(dir: *mut c_void) -> c_int;
    fn getrlimit(resource: c_int, rl: *mut Rlimit) -> c_int;
    fn setrlimit(resource: c_int, rl: *const Rlimit) -> c_int;
    fn sysctlbyname(name: *const c_char, old: *mut c_void, oldlen: *mut usize, new: *const c_void, newlen: usize) -> c_int;
}

fn cpath(path: &[u8]) -> io::Result<CString> {
    CString::new(path).map_err(|_| io::Error::from(io::ErrorKind::InvalidInput))
}

fn owned(fd: c_int) -> io::Result<OwnedFd> {
    if fd < 0 {
        Err(io::Error::last_os_error())
    } else {
        // SAFETY: descritor recém-aberto, sem outro dono.
        Ok(unsafe { OwnedFd::from_raw_fd(fd) })
    }
}

/// `open(2)` com um caminho em bytes.
pub fn open_path(path: &[u8], flags: c_int) -> io::Result<OwnedFd> {
    let c = cpath(path)?;
    // SAFETY: caminho terminado em zero; sem modo (não cria arquivo).
    owned(unsafe { open(c.as_ptr(), flags) })
}

/// `openat(2)` relativo a uma pasta aberta.
pub fn open_at(dir: &OwnedFd, name: &[u8], flags: c_int) -> io::Result<OwnedFd> {
    let c = cpath(name)?;
    // SAFETY: descritor válido e nome terminado em zero.
    owned(unsafe { openat(dir.as_raw_fd(), c.as_ptr(), flags) })
}

/// `fcntl(F_GETPATH)`: o caminho que o kernel associa ao descritor. **Não prova nada:**
/// depois de uma exclusão, devolve o caminho antigo (P1, primeira entrega).
pub fn get_path(fd: &OwnedFd) -> io::Result<Vec<u8>> {
    let mut buf = vec![0u8; MAXPATHLEN];
    // SAFETY: F_GETPATH escreve até MAXPATHLEN bytes, terminados em zero.
    let r = unsafe { fcntl(fd.as_raw_fd(), F_GETPATH, buf.as_mut_ptr()) };
    if r == -1 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: o kernel termina o caminho em zero dentro do buffer.
    let s = unsafe { CStr::from_ptr(buf.as_ptr().cast()) };
    Ok(s.to_bytes().to_vec())
}

/// Identificador da pasta e data de criação, pelo descritor.
pub fn common_identity(fd: &OwnedFd) -> io::Result<(u64, (i64, i64))> {
    let mut al = AttrList { bitmapcount: ATTR_BIT_MAP_COUNT, reserved: 0, commonattr: ATTR_CMN_CRTIME | ATTR_CMN_FILEID, volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0 };
    let mut buf = [0u8; 4 + 16 + 8];
    // SAFETY: buffer do tamanho dos atributos pedidos.
    let r = unsafe { fgetattrlist(fd.as_raw_fd(), &mut al, buf.as_mut_ptr().cast(), buf.len(), 0) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    // Ordem dos atributos no buffer: a dos bits (CRTIME antes de FILEID).
    let sec = i64::from_ne_bytes(buf[4..12].try_into().unwrap());
    let nsec = i64::from_ne_bytes(buf[12..20].try_into().unwrap());
    let fileid = u64::from_ne_bytes(buf[20..28].try_into().unwrap());
    Ok((fileid, (sec, nsec)))
}

/// UUID do volume que contém o objeto do descritor.
pub fn volume_uuid(fd: &OwnedFd) -> io::Result<[u8; 16]> {
    let mut al = AttrList { bitmapcount: ATTR_BIT_MAP_COUNT, reserved: 0, commonattr: 0, volattr: ATTR_VOL_INFO | ATTR_VOL_UUID, dirattr: 0, fileattr: 0, forkattr: 0 };
    let mut buf = [0u8; 4 + 16];
    // SAFETY: buffer do tamanho do atributo pedido.
    let r = unsafe { fgetattrlist(fd.as_raw_fd(), &mut al, buf.as_mut_ptr().cast(), buf.len(), 0) };
    if r != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(buf[4..20].try_into().unwrap())
}

/// Nomes (bytes) das entradas de uma pasta aberta, sem `.` e `..`. Lê por uma cópia do
/// descritor, para não consumir o original.
pub fn list_names(dir: &OwnedFd) -> io::Result<Vec<Vec<u8>>> {
    // SAFETY: dup de um descritor válido.
    let copy = unsafe { dup(dir.as_raw_fd()) };
    if copy < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: fdopendir assume o descritor copiado; closedir o fecha.
    let d = unsafe { fdopendir(copy) };
    if d.is_null() {
        return Err(io::Error::last_os_error());
    }
    let mut out = Vec::new();
    loop {
        // SAFETY: d é um DIR* válido até o closedir.
        let e = unsafe { readdir(d) };
        if e.is_null() {
            break;
        }
        // SAFETY: entrada válida até a próxima chamada de readdir.
        let e = unsafe { &*e };
        let name: Vec<u8> = e.name[..e.namlen as usize].iter().map(|&c| c as u8).collect();
        if name != b"." && name != b".." {
            out.push(name);
        }
    }
    // SAFETY: fecha o DIR* e o descritor copiado.
    unsafe { closedir(d) };
    out.sort();
    Ok(out)
}

pub fn new_kqueue() -> io::Result<OwnedFd> {
    // SAFETY: sem argumentos.
    owned(unsafe { kqueue() })
}

/// Registra avisos de vnode do descritor no kqueue.
pub fn watch_vnode(kq: &OwnedFd, fd: &OwnedFd) -> io::Result<()> {
    let ev = KEvent {
        ident: fd.as_raw_fd() as usize,
        filter: EVFILT_VNODE,
        flags: EV_ADD | EV_CLEAR,
        fflags: NOTE_DELETE | NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_LINK | NOTE_RENAME | NOTE_REVOKE,
        data: 0,
        udata: std::ptr::null_mut(),
    };
    // SAFETY: uma mudança, nenhum evento de saída.
    let r = unsafe { kevent(kq.as_raw_fd(), &ev, 1, std::ptr::null_mut(), 0, std::ptr::null()) };
    if r < 0 { Err(io::Error::last_os_error()) } else { Ok(()) }
}

/// Lê, sem esperar, os avisos acumulados e devolve a união dos marcadores.
pub fn drain_vnode(kq: &OwnedFd) -> u32 {
    let zero = Timespec { sec: 0, nsec: 0 };
    let mut out = [KEvent { ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: std::ptr::null_mut() }; 8];
    let mut all = 0;
    loop {
        // SAFETY: buffer de saída com 8 posições; tempo limite zero.
        let n = unsafe { kevent(kq.as_raw_fd(), std::ptr::null(), 0, out.as_mut_ptr(), 8, &zero) };
        if n <= 0 {
            break;
        }
        for e in &out[..n as usize] {
            all |= e.fflags;
        }
    }
    all
}

pub fn raw(fd: &OwnedFd) -> RawFd {
    fd.as_raw_fd()
}

/// Limite flexível e rígido de descritores do processo.
pub fn nofile_limits() -> (u64, u64) {
    let mut rl = Rlimit { cur: 0, max: 0 };
    // SAFETY: estrutura de saída válida.
    unsafe { getrlimit(RLIMIT_NOFILE, &mut rl) };
    (rl.cur, rl.max)
}

/// Pede um limite flexível novo (o rígido não muda).
pub fn set_soft_nofile(soft: u64) -> io::Result<()> {
    let (_, max) = nofile_limits();
    let rl = Rlimit { cur: soft, max };
    // SAFETY: estrutura de entrada válida.
    if unsafe { setrlimit(RLIMIT_NOFILE, &rl) } == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
}

/// `kern.maxfilesperproc`: o teto real por processo, que o `setrlimit` não informa.
pub fn max_files_per_proc() -> io::Result<u64> {
    let mut v: c_int = 0;
    let mut len = std::mem::size_of::<c_int>();
    let name = c"kern.maxfilesperproc";
    // SAFETY: leitura de um inteiro.
    let r = unsafe { sysctlbyname(name.as_ptr(), (&mut v as *mut c_int).cast(), &mut len, std::ptr::null(), 0) };
    if r != 0 { Err(io::Error::last_os_error()) } else { Ok(v as u64) }
}
