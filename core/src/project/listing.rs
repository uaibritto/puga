//! Listagem de uma pasta (ADR 0006, T1): descida por `openat` relativo à pasta pai a
//! partir do descritor conferido da raiz, sempre com `O_NOFOLLOW | O_DIRECTORY`, e
//! `fdopendir`/`readdir`. Nome em bytes, tipo e identificador, sem `stat` (salvo nos
//! volumes que devolvem `DT_UNKNOWN`). Links nunca são seguidos.
//!
//! Cada descida segura no máximo dois descritores (a pasta atual e a próxima) e fecha a
//! pai assim que abre a filha. Erro nunca vira lista vazia, e uma leitura interrompida
//! nunca devolve a parte já lida (RB6). Depois da leitura, a pasta é conferida: uma
//! pasta apagada ou substituída enquanto era lida dá erro, não lista vazia.

use std::os::fd::OwnedFd;

pub use super::os::EntryKind;
use super::os;

/// Uma entrada de pasta. `name` são os bytes do sistema de arquivos: é a chave, nunca o
/// texto exibido (RB4).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Entry {
    pub name: Vec<u8>,
    pub kind: EntryKind,
    pub file_id: u64,
}

/// Por que a listagem falhou. "Volume indisponível" só quando o sistema informa (ADR
/// 0006, seção 7, item 6.4).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ListError {
    PermissionDenied,
    NotFound,
    /// Não é uma pasta, ou um componente do caminho é um link (não seguido).
    NotADirectory,
    VolumeUnavailable,
    Io(i32),
}

impl ListError {
    fn from_io(e: &std::io::Error) -> ListError {
        match e.raw_os_error() {
            Some(os::EACCES) | Some(os::EPERM) => ListError::PermissionDenied,
            Some(os::ENOENT) => ListError::NotFound,
            Some(os::ENOTDIR) | Some(os::ELOOP) => ListError::NotADirectory,
            Some(os::ENXIO) | Some(os::ENODEV) | Some(os::EBADF) => ListError::VolumeUnavailable,
            Some(code) => ListError::Io(code),
            None => ListError::Io(os::EIO),
        }
    }
}

const DIR_FLAGS: i32 = os::O_RDONLY | os::O_DIRECTORY | os::O_NOFOLLOW | os::O_CLOEXEC;

/// Lista a pasta em `components` (nomes a partir da raiz; vazio é a própria raiz). A
/// ordem das entradas é a do sistema: a ordem de exibição é do Swift (T2).
pub fn list(root: &OwnedFd, components: &[Vec<u8>]) -> Result<Vec<Entry>, ListError> {
    let mut current = os::open_at(root, b".", DIR_FLAGS).map_err(|e| ListError::from_io(&e))?;
    for name in components {
        current = os::open_at(&current, name, DIR_FLAGS).map_err(|e| ListError::from_io(&e))?;
    }
    read_verified(&current)
}

/// Lê uma pasta já aberta e confere, **depois da leitura**, que ela ainda é a pasta que
/// está no lugar. Uma pasta apagada depois de aberta é lida como vazia, sem erro
/// (medido na P1 em APFS, HFS+ e FAT32), e isso não pode virar uma lista vazia válida
/// (RB6): o caminho atual do descritor é aberto de novo e a identidade (identificador e
/// data de criação) tem de ser a mesma. Se não for, a pasta foi apagada ou substituída.
pub fn read_verified(dir: &OwnedFd) -> Result<Vec<Entry>, ListError> {
    let err = |e: std::io::Error| ListError::from_io(&e);
    let raw = os::read_dir(dir).map_err(err)?;
    let listed = os::common_identity(dir).map_err(err)?;
    let path = os::get_path(dir).map_err(err)?;
    let again = os::open_path(&path, os::O_EVTONLY | os::O_DIRECTORY | os::O_NOFOLLOW | os::O_CLOEXEC).map_err(err)?;
    if os::common_identity(&again).map_err(err)? != listed {
        return Err(ListError::NotFound);
    }
    Ok(raw.into_iter().map(|r| Entry { name: r.name, kind: r.kind, file_id: r.file_id }).collect())
}
