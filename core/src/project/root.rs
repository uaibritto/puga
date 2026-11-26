//! Raiz do projeto com identidade (ADR 0006, T6; A2 aprovado pelo fundador em
//! 2026-11-26, condições 1 a 6; evidência em `docs/benchmarks/bloco-8-p1-a2-c3.md`).
//!
//! - O `F_GETPATH` dá só um caminho **candidato**, nunca prova de identidade.
//! - O candidato é aberto com `O_NOFOLLOW | O_DIRECTORY`, e a identidade é conferida
//!   **pelo descritor aberto**. As operações seguintes (listagens) partem dele.
//! - O descritor conferido é `O_EVTONLY`: um descritor comum de pasta impede ejetar o
//!   volume (P1); o `O_EVTONLY` não impede e serve de base para `openat`.
//! - A conferência periódica é de quem chama ([`RootHandle::check`] a cada poucos
//!   segundos, ADR 0005, seção 3.2, item 5). Avisos (kqueue, `RootChanged`) só a
//!   antecipam.
//! - Uma pasta com outra identidade nunca é aceita, nem na readoção.
//! - SMB e outros volumes de rede: sem garantia (não medidos).

use std::io;
use std::os::fd::OwnedFd;

use super::os;

/// Identidade da raiz (ADR 0005, seção 3.2): UUID do volume, identificador da pasta e
/// data de criação. O caminho não faz parte dela.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RootIdentity {
    pub volume: [u8; 16],
    pub file_id: u64,
    pub created: (i64, i64),
}

impl RootIdentity {
    fn of(fd: &OwnedFd) -> io::Result<RootIdentity> {
        let (file_id, created) = os::common_identity(fd)?;
        Ok(RootIdentity { volume: os::volume_uuid(fd)?, file_id, created })
    }
}

/// Resultado de uma conferência da raiz.
#[derive(Debug)]
pub enum RootCheck {
    /// Identidade conferida. `dir` é a pasta aberta e conferida (`O_EVTONLY`), base das
    /// listagens; `moved` diz se o caminho mudou desde a última conferência.
    Found { path: Vec<u8>, moved: bool, dir: OwnedFd },
    /// Há uma pasta no caminho candidato, com outra identidade: "A pasta foi
    /// substituída". O projeto deixa de listar até ser reaberto.
    Replaced { path: Vec<u8> },
    /// Nada no caminho candidato, ou não é uma pasta: "Pasta não encontrada".
    NotFound { path: Vec<u8> },
    /// O descritor perdeu o volume (`EBADF`, `ENXIO`): "Volume indisponível".
    VolumeGone,
    /// A identidade não pôde ser lida: nada é concluído a favor da pasta.
    Unverifiable { path: Vec<u8>, error: io::Error },
}

/// Raiz acompanhada: um descritor `O_EVTONLY` na pasta e a identidade original.
pub struct RootHandle {
    identity: RootIdentity,
    path: Vec<u8>,
    watch: Option<OwnedFd>,
}

const ROOT_FLAGS: i32 = os::O_EVTONLY | os::O_DIRECTORY | os::O_NOFOLLOW | os::O_CLOEXEC;

/// Por que a raiz não pôde ser aberta.
#[derive(Debug)]
pub enum RootOpenError {
    /// O caminho não é uma pasta, ou é um link (links nunca são seguidos).
    NotADirectory,
    NotFound,
    PermissionDenied,
    Other(io::Error),
}

impl RootHandle {
    /// Abre a raiz pelo caminho **canônico** (links já resolvidos por quem chama).
    pub fn open(path: &[u8]) -> Result<RootHandle, RootOpenError> {
        let fd = os::open_path(path, ROOT_FLAGS).map_err(|e| match e.raw_os_error() {
            Some(os::ENOTDIR) | Some(os::ELOOP) => RootOpenError::NotADirectory,
            Some(os::ENOENT) => RootOpenError::NotFound,
            Some(os::EACCES) | Some(os::EPERM) => RootOpenError::PermissionDenied,
            _ => RootOpenError::Other(e),
        })?;
        let identity = RootIdentity::of(&fd).map_err(RootOpenError::Other)?;
        Ok(RootHandle { identity, path: path.to_vec(), watch: Some(fd) })
    }

    pub fn identity(&self) -> RootIdentity {
        self.identity
    }

    /// Último caminho conferido (o rótulo exibido; não prova identidade).
    pub fn path(&self) -> &[u8] {
        &self.path
    }

    /// Ainda há descritor na raiz (falso depois de "volume indisponível").
    pub fn is_attached(&self) -> bool {
        self.watch.is_some()
    }

    /// Conferência: candidato pelo `F_GETPATH`, abertura sem seguir links e identidade
    /// pelo descritor aberto. Sem descritor (volume saiu), tenta a readoção.
    pub fn check(&mut self) -> RootCheck {
        let Some(fd) = self.watch.as_ref() else {
            return self.reacquire();
        };
        match os::get_path(fd) {
            Ok(candidate) => self.verify(candidate),
            Err(e) if matches!(e.raw_os_error(), Some(os::EBADF) | Some(os::ENXIO)) => {
                self.watch = None;
                RootCheck::VolumeGone
            }
            Err(e) => RootCheck::Unverifiable { path: self.path.clone(), error: e },
        }
    }

    /// Avisa que o volume saiu (`REVOKE` vindo do adaptador): solta o descritor, para
    /// não atrasar a ejeção.
    pub fn volume_revoked(&mut self) {
        self.watch = None;
    }

    /// Readoção pelo último caminho conhecido, sempre com a conferência. Só volta a
    /// acompanhar a pasta se a identidade for a original.
    pub fn reacquire(&mut self) -> RootCheck {
        let path = self.path.clone();
        let check = self.verify(path.clone());
        if let RootCheck::Found { .. } = check {
            match os::open_path(&path, ROOT_FLAGS) {
                Ok(fd) => self.watch = Some(fd),
                Err(e) => return RootCheck::Unverifiable { path, error: e },
            }
        }
        check
    }

    fn verify(&mut self, candidate: Vec<u8>) -> RootCheck {
        let dir = match os::open_path(&candidate, ROOT_FLAGS) {
            Ok(d) => d,
            Err(e) => {
                return match e.raw_os_error() {
                    Some(os::ENOENT) | Some(os::ENOTDIR) | Some(os::ELOOP) => RootCheck::NotFound { path: candidate },
                    Some(os::ENXIO) | Some(os::EBADF) | Some(os::ENODEV) => RootCheck::VolumeGone,
                    _ => RootCheck::Unverifiable { path: candidate, error: e },
                };
            }
        };
        match RootIdentity::of(&dir) {
            Ok(id) if id == self.identity => {
                let moved = candidate != self.path;
                self.path = candidate.clone();
                RootCheck::Found { path: candidate, moved, dir }
            }
            Ok(_) => RootCheck::Replaced { path: candidate },
            Err(e) => RootCheck::Unverifiable { path: candidate, error: e },
        }
    }
}
