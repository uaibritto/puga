//! Chamadas ao sistema usadas pelo salvamento.
//!
//! Ficam atrás de [`Sys`] para que os testes injetem falhas que não dá para provocar
//! de forma confiável com o sistema real (sincronização, troca de nome). O código de
//! produção usa sempre [`RealSys`]; não há caminho alternativo fora dos testes.
//!
//! As funções do macOS são declaradas diretamente (sem crate de terceiros, bloco 1, B4).

use std::ffi::{CString, c_char, c_int, c_void};
use std::fs::File;
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::io::AsRawFd;
use std::path::Path;

/// `F_FULLFSYNC` em `<sys/fcntl.h>` do macOS.
const F_FULLFSYNC: c_int = 51;
/// `ENOTSUP` e `EOPNOTSUPP` em `<sys/errno.h>` do macOS: as únicas respostas tratadas
/// como "o volume não suporta `F_FULLFSYNC`".
const ENOTSUP: i32 = 45;
const EOPNOTSUPP: i32 = 102;

/// `COPYFILE_ACL` em `<copyfile.h>`: só a ACL. Os atributos estendidos são copiados um
/// a um (abaixo) porque o `copyfile` reescreve a marca de quarentena (observado no
/// teste B5.10: outros indicadores, outra data, sem o agente), e `COPYFILE_STAT`
/// copiaria as datas: o arquivo salvo precisa da data de modificação atual.
const COPYFILE_ACL: u32 = 1 << 0;
/// `XATTR_NOFOLLOW` em `<sys/xattr.h>`.
const XATTR_NOFOLLOW: c_int = 0x0001;

unsafe extern "C" {
    fn fcntl(fd: c_int, cmd: c_int, ...) -> c_int;
    fn fsync(fd: c_int) -> c_int;
    fn copyfile(from: *const c_char, to: *const c_char, state: *mut c_void, flags: u32) -> c_int;
    fn listxattr(path: *const c_char, namebuf: *mut c_char, size: usize, options: c_int) -> isize;
    fn getxattr(path: *const c_char, name: *const c_char, value: *mut c_void, size: usize, position: u32, options: c_int) -> isize;
    fn setxattr(path: *const c_char, name: *const c_char, value: *const c_void, size: usize, position: u32, options: c_int) -> c_int;
    fn geteuid() -> u32;
}

/// Usuário efetivo do processo (dono esperado da pasta de recuperação, D2).
pub(crate) fn current_uid() -> u32 {
    // SAFETY: sem argumentos, sempre bem-sucedida.
    unsafe { geteuid() }
}

/// Nomes dos atributos estendidos de `path` (sem seguir symlink).
fn xattr_names(path: &CString) -> io::Result<Vec<CString>> {
    // SAFETY: consulta de tamanho com buffer nulo.
    let size = unsafe { listxattr(path.as_ptr(), std::ptr::null_mut(), 0, XATTR_NOFOLLOW) };
    if size < 0 {
        return Err(io::Error::last_os_error());
    }
    let mut buf = vec![0u8; size as usize];
    // SAFETY: buffer com o tamanho informado.
    let n = unsafe { listxattr(path.as_ptr(), buf.as_mut_ptr().cast(), buf.len(), XATTR_NOFOLLOW) };
    if n < 0 {
        return Err(io::Error::last_os_error());
    }
    buf.truncate(n as usize);
    Ok(buf.split(|&b| b == 0).filter(|s| !s.is_empty()).map(|s| CString::new(s).unwrap()).collect())
}

/// Valor de um atributo, ou `None` se não existir.
fn xattr_get(path: &CString, name: &CString) -> io::Result<Option<Vec<u8>>> {
    // SAFETY: consulta de tamanho com buffer nulo.
    let size = unsafe { getxattr(path.as_ptr(), name.as_ptr(), std::ptr::null_mut(), 0, 0, XATTR_NOFOLLOW) };
    if size < 0 {
        let e = io::Error::last_os_error();
        return if e.raw_os_error() == Some(93) { Ok(None) } else { Err(e) }; // ENOATTR
    }
    let mut buf = vec![0u8; size as usize];
    // SAFETY: buffer com o tamanho informado.
    let n = unsafe { getxattr(path.as_ptr(), name.as_ptr(), buf.as_mut_ptr().cast(), buf.len(), 0, XATTR_NOFOLLOW) };
    if n < 0 {
        return Err(io::Error::last_os_error());
    }
    buf.truncate(n as usize);
    Ok(Some(buf))
}

/// Copia cada atributo estendido byte a byte. Atributos que o sistema já pôs no
/// arquivo novo com o mesmo valor não são regravados.
fn copy_xattrs(from: &CString, to: &CString) -> io::Result<()> {
    for name in xattr_names(from)? {
        let Some(value) = xattr_get(from, &name)? else { continue };
        if xattr_get(to, &name)?.as_deref() == Some(&value[..]) {
            continue;
        }
        // SAFETY: strings C e buffer válidos.
        let r = unsafe { setxattr(to.as_ptr(), name.as_ptr(), value.as_ptr().cast(), value.len(), 0, XATTR_NOFOLLOW) };
        if r != 0 {
            let e = io::Error::last_os_error();
            return Err(io::Error::new(e.kind(), format!("atributo {}: {e}", name.to_string_lossy())));
        }
    }
    Ok(())
}

/// Resultado de `fcntl(F_FULLFSYNC)`.
#[derive(Debug)]
pub enum FullSyncError {
    /// O sistema indicou que o volume não suporta `F_FULLFSYNC` (`ENOTSUP`/`EOPNOTSUPP`).
    Unsupported,
    /// Qualquer outra falha: o salvamento é abortado, sem recorrer ao `fsync`.
    Failed(io::Error),
}

/// Operações do salvamento que podem falhar por motivos do sistema.
pub trait Sys {
    fn write_all(&self, file: &mut File, bytes: &[u8]) -> io::Result<()>;
    /// `fcntl(F_FULLFSYNC)` no descritor do arquivo.
    fn full_fsync(&self, file: &File) -> Result<(), FullSyncError>;
    /// `fsync` no descritor do arquivo (alternativa, durabilidade reduzida).
    fn fsync(&self, file: &File) -> io::Result<()>;
    /// Copia ACL e atributos estendidos de `from` para `to`, sem alterar valores.
    fn copy_metadata(&self, from: &Path, to: &Path) -> io::Result<()>;
    /// Troca atômica de nome (`rename(2)`).
    fn rename(&self, from: &Path, to: &Path) -> io::Result<()>;
    /// `fsync` no descritor da pasta, depois da troca.
    fn fsync_dir(&self, dir: &Path) -> io::Result<()>;
}

/// Implementação real, usada pelo app.
pub struct RealSys;

fn cstring(path: &Path) -> io::Result<CString> {
    CString::new(path.as_os_str().as_bytes()).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "caminho com byte nulo"))
}

impl Sys for RealSys {
    fn write_all(&self, file: &mut File, bytes: &[u8]) -> io::Result<()> {
        io::Write::write_all(file, bytes)
    }

    fn full_fsync(&self, file: &File) -> Result<(), FullSyncError> {
        // SAFETY: descritor válido enquanto `file` existe; F_FULLFSYNC não recebe argumento.
        let r = unsafe { fcntl(file.as_raw_fd(), F_FULLFSYNC) };
        if r == 0 {
            return Ok(());
        }
        let err = io::Error::last_os_error();
        match err.raw_os_error() {
            Some(ENOTSUP | EOPNOTSUPP) => Err(FullSyncError::Unsupported),
            _ => Err(FullSyncError::Failed(err)),
        }
    }

    fn fsync(&self, file: &File) -> io::Result<()> {
        // SAFETY: descritor válido enquanto `file` existe.
        if unsafe { fsync(file.as_raw_fd()) } == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
    }

    fn copy_metadata(&self, from: &Path, to: &Path) -> io::Result<()> {
        let (f, t) = (cstring(from)?, cstring(to)?);
        // SAFETY: strings C válidas; `state` nulo é permitido pela API.
        let r = unsafe { copyfile(f.as_ptr(), t.as_ptr(), std::ptr::null_mut(), COPYFILE_ACL) };
        if r != 0 {
            return Err(io::Error::last_os_error());
        }
        copy_xattrs(&f, &t)
    }

    fn rename(&self, from: &Path, to: &Path) -> io::Result<()> {
        std::fs::rename(from, to)
    }

    fn fsync_dir(&self, dir: &Path) -> io::Result<()> {
        let d = File::open(dir)?;
        // SAFETY: descritor válido enquanto `d` existe.
        if unsafe { fsync(d.as_raw_fd()) } == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
    }
}
