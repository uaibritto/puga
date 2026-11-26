//! Orçamento de descritores do kqueue (ADR 0006, seção 6.2), experimental.
//!
//! `orçamento = max(0, min(1.024, limite efetivo − reserva))`, com o limite efetivo
//! igual ao menor entre o limite flexível e `kern.maxfilesperproc` (P1: o `setrlimit`
//! aceita valores acima do teto do kernel sem erro, mas o kernel não passa dele).
//! A reserva de 265 é o valor **provisório de planejamento** aprovado para experimentar
//! (cenário S3 + 25%), não um valor de produto.

use crate::sys;
use std::io;
use std::os::fd::OwnedFd;

pub const LOGICAL_CAP: u64 = 1024;
pub const PLANNING_RESERVE: u64 = 265;

pub fn effective_limit() -> u64 {
    let (soft, _) = sys::nofile_limits();
    match sys::max_files_per_proc() {
        Ok(k) => soft.min(k),
        Err(_) => soft,
    }
}

pub fn kqueue_budget(effective: u64, reserve: u64) -> u64 {
    effective.saturating_sub(reserve).min(LOGICAL_CAP)
}

/// Observadores de pastas amplas contados contra o orçamento. Além dele, a pasta fica
/// "não observada" ("possivelmente desatualizada"), e nada a observa de outro jeito.
pub struct Observers {
    budget: u64,
    open: Vec<OwnedFd>,
}

pub enum Registration {
    Observed,
    NotObserved,
    Failed(io::Error),
}

impl Observers {
    pub fn new(budget: u64) -> Observers { Observers { budget, open: Vec::new() } }
    pub fn count(&self) -> usize { self.open.len() }

    pub fn register(&mut self, dir: &[u8]) -> Registration {
        if self.open.len() as u64 >= self.budget {
            return Registration::NotObserved;
        }
        match sys::open_path(dir, sys::O_EVTONLY | sys::O_DIRECTORY | sys::O_NOFOLLOW | sys::O_CLOEXEC) {
            Ok(fd) => { self.open.push(fd); Registration::Observed }
            Err(e) => Registration::Failed(e),
        }
    }

    pub fn release_all(&mut self) { self.open.clear(); }
}
