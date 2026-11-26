//! Orçamento de descritores do kqueue nas pastas amplas (ADR 0006, seção 6.2).
//!
//! `orçamento = max(0, min(teto lógico, limite efetivo − reserva))`, com o limite
//! efetivo igual ao menor entre o limite flexível do processo e `kern.maxfilesperproc`.
//!
//! **A reserva e o limite do processo são parâmetros de quem chama:** os valores de
//! planejamento aprovados para experimentar (reserva 265, limite candidato 2.048) são
//! provisórios e não estão fixados aqui. Este módulo não eleva o limite do processo.

use super::os;

/// Teto lógico do kqueue no app inteiro (não é uma reserva do sistema operacional).
pub const LOGICAL_CAP: u64 = 1024;

/// Limite efetivo de descritores do processo agora.
pub fn effective_limit() -> u64 {
    let soft = os::soft_nofile_limit();
    os::max_files_per_proc().map_or(soft, |k| soft.min(k))
}

/// Orçamento do kqueue para um limite efetivo e uma reserva (nunca negativo).
pub fn kqueue_budget(effective_limit: u64, reserve: u64) -> u64 {
    effective_limit.saturating_sub(reserve).min(LOGICAL_CAP)
}

/// Contagem dos observadores das pastas amplas, de todos os projetos abertos. O núcleo
/// decide quem pode ser observado; o adaptador abre e fecha os descritores.
#[derive(Debug)]
pub struct DescriptorBudget {
    capacity: u64,
    in_use: u64,
}

impl DescriptorBudget {
    pub fn new(capacity: u64) -> DescriptorBudget {
        DescriptorBudget { capacity, in_use: 0 }
    }

    pub fn capacity(&self) -> u64 {
        self.capacity
    }

    pub fn in_use(&self) -> u64 {
        self.in_use
    }

    pub(crate) fn try_acquire(&mut self) -> bool {
        if self.in_use < self.capacity {
            self.in_use += 1;
            true
        } else {
            false
        }
    }

    pub(crate) fn release(&mut self) {
        debug_assert!(self.in_use > 0, "liberação sem aquisição");
        self.in_use = self.in_use.saturating_sub(1);
    }
}
