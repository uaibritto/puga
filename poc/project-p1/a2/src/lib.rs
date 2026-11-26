//! Bloco 8, P1: A2 experimental e orçamento de descritores (código de investigação).
//!
//! **A2 (ADR 0006, T6, decisão do fundador de 2026-11-26):**
//! 1. o `F_GETPATH` dá só um caminho **candidato**, nunca prova de identidade;
//! 2. o candidato é aberto com `O_NOFOLLOW | O_DIRECTORY`, a identidade é conferida
//!    **pelo descritor aberto**, e tudo o que vem depois é feito a partir dele;
//! 3. a conferência periódica é de quem chama ([`RootWatch::check`] a cada poucos
//!    segundos): os avisos do kqueue só antecipam a conferência;
//! 4. uma pasta com outra identidade nunca é aceita como a raiz.

pub mod budget;
pub mod sys;

use std::io;
use std::os::fd::OwnedFd;

/// Identidade da raiz (ADR 0005, seção 3.2): UUID do volume, identificador da pasta e
/// data de criação. O caminho não faz parte dela.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Identity {
    pub volume: [u8; 16],
    pub file_id: u64,
    pub created: (i64, i64),
}

impl Identity {
    pub fn of(fd: &OwnedFd) -> io::Result<Identity> {
        let (file_id, created) = sys::common_identity(fd)?;
        let volume = sys::volume_uuid(fd)?;
        Ok(Identity { volume, file_id, created })
    }
}

/// Avisos do kqueue acumulados desde a última conferência (só informativos).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Notes(pub u32);

impl Notes {
    pub fn deleted(self) -> bool { self.0 & sys::NOTE_DELETE != 0 }
    pub fn renamed(self) -> bool { self.0 & sys::NOTE_RENAME != 0 }
    pub fn revoked(self) -> bool { self.0 & sys::NOTE_REVOKE != 0 }
}

/// Resultado de uma conferência.
#[derive(Debug)]
pub enum State {
    /// Identidade conferida no caminho candidato. `dir` é a pasta aberta e conferida:
    /// as operações seguintes partem dele, não do caminho.
    Found { path: Vec<u8>, moved: bool, dir: OwnedFd },
    /// Há uma pasta no caminho candidato, mas com outra identidade (T6: "A pasta foi
    /// substituída"). Nunca é aceita.
    Replaced { path: Vec<u8> },
    /// Nada no caminho candidato, ou não é uma pasta (T6: "Pasta não encontrada").
    NotFound { path: Vec<u8> },
    /// O descritor perdeu o volume (`REVOKE`, `EBADF`): "Volume indisponível".
    VolumeGone,
    /// A identidade não pôde ser lida no candidato: nada é concluído a favor da pasta.
    Unverifiable { path: Vec<u8>, error: io::Error },
}

impl State {
    pub fn name(&self) -> &'static str {
        match self {
            State::Found { moved: false, .. } => "encontrada",
            State::Found { moved: true, .. } => "encontrada em caminho novo",
            State::Replaced { .. } => "substituída",
            State::NotFound { .. } => "não encontrada",
            State::VolumeGone => "volume indisponível",
            State::Unverifiable { .. } => "identidade ilegível",
        }
    }
}

/// Raiz acompanhada pelo A2: um descritor `O_EVTONLY` na pasta e um kqueue.
pub struct RootWatch {
    identity: Identity,
    last_path: Vec<u8>,
    watch: Option<(OwnedFd, OwnedFd)>, // (descritor O_EVTONLY, kqueue)
}

/// O candidato é aberto com `O_EVTONLY`: um descritor comum (`O_RDONLY`) de uma pasta
/// impede ejetar o volume enquanto estiver aberto (medido na P1); o `O_EVTONLY` não
/// impede e ainda serve de base para `openat` e para ler a pasta (`fdopendir`).
const DIR_FLAGS: i32 = sys::O_EVTONLY | sys::O_DIRECTORY | sys::O_NOFOLLOW | sys::O_CLOEXEC;
const EVT_FLAGS: i32 = sys::O_EVTONLY | sys::O_DIRECTORY | sys::O_NOFOLLOW | sys::O_CLOEXEC;

fn arm(path: &[u8]) -> io::Result<(OwnedFd, OwnedFd)> {
    let evt = sys::open_path(path, EVT_FLAGS)?;
    let kq = sys::new_kqueue()?;
    sys::watch_vnode(&kq, &evt)?;
    Ok((evt, kq))
}

impl RootWatch {
    /// Abre a raiz pelo caminho canônico (links já resolvidos por quem chama). Um link
    /// no último componente é recusado (`ELOOP`/`ENOTDIR`), nunca seguido.
    pub fn open(path: &[u8]) -> io::Result<RootWatch> {
        let (evt, kq) = arm(path)?;
        let identity = Identity::of(&evt)?;
        Ok(RootWatch { identity, last_path: path.to_vec(), watch: Some((evt, kq)) })
    }

    pub fn identity(&self) -> Identity { self.identity }
    pub fn last_path(&self) -> &[u8] { &self.last_path }
    pub fn is_armed(&self) -> bool { self.watch.is_some() }

    /// Avisos acumulados, sem conferir nada.
    pub fn notes(&self) -> Notes {
        self.watch.as_ref().map(|(_, kq)| Notes(sys::drain_vnode(kq))).unwrap_or_default()
    }

    /// Conferência: candidato pelo `F_GETPATH`, abertura sem seguir links, identidade
    /// pelo descritor aberto. Chamada a cada aviso e periodicamente.
    pub fn check(&mut self) -> (Notes, State) {
        let Some((evt, _)) = self.watch.as_ref() else {
            return (Notes::default(), self.reacquire());
        };
        let notes = self.notes();
        if notes.revoked() {
            self.watch = None;
            return (notes, State::VolumeGone);
        }
        let candidate = match sys::get_path(evt) {
            Ok(p) => p,
            Err(e) if matches!(e.raw_os_error(), Some(sys::EBADF) | Some(sys::ENXIO)) => {
                self.watch = None;
                return (notes, State::VolumeGone);
            }
            Err(e) => return (notes, State::Unverifiable { path: self.last_path.clone(), error: e }),
        };
        (notes, self.verify(candidate))
    }

    /// Depois de "Volume indisponível": tenta de novo pelo último caminho conhecido,
    /// sempre com a conferência. Só volta a observar se a identidade for a original.
    pub fn reacquire(&mut self) -> State {
        let path = self.last_path.clone();
        let state = self.verify(path.clone());
        if let State::Found { .. } = state {
            match arm(&path) {
                Ok(w) => self.watch = Some(w),
                Err(e) => return State::Unverifiable { path, error: e },
            }
        }
        state
    }

    fn verify(&mut self, candidate: Vec<u8>) -> State {
        let dir = match sys::open_path(&candidate, DIR_FLAGS) {
            Ok(d) => d,
            Err(e) => {
                return match e.raw_os_error() {
                    Some(sys::ENOENT) | Some(sys::ENOTDIR) | Some(sys::ELOOP) => State::NotFound { path: candidate },
                    Some(sys::ENXIO) | Some(sys::EBADF) => State::VolumeGone,
                    _ => State::Unverifiable { path: candidate, error: e },
                };
            }
        };
        match Identity::of(&dir) {
            Ok(id) if id == self.identity => {
                let moved = candidate != self.last_path;
                self.last_path = candidate.clone();
                State::Found { path: candidate, moved, dir }
            }
            Ok(_) => State::Replaced { path: candidate },
            Err(e) => State::Unverifiable { path: candidate, error: e },
        }
    }
}
