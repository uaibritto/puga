//! Orçamento de memória e degradação progressiva do destaque.
//!
//! O pico de memória do destaque completo é linear no tamanho do texto (T4 da
//! validação, `docs/benchmarks/poc-4-validation.md`): ~45× em Rust e ~160× em
//! Markdown com edição. A política escolhe um de três modos por documento:
//!
//! - [`HighlightMode::Full`]: árvore do documento inteiro, reparse incremental;
//! - [`HighlightMode::Window`]: só uma janela em volta do viewport é parseada,
//!   do zero, a cada pedido; memória proporcional à janela, não ao documento;
//! - [`HighlightMode::Off`]: sem destaque estrutural.
//!
//! O modo é reavaliado a cada pedido, com histerese para não oscilar quando o
//! documento fica perto de um limite.

use std::ops::Range;
use std::time::Duration;

use crate::language::LanguageId;

const MIB: usize = 1 << 20;
const KIB: usize = 1 << 10;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum HighlightMode {
    #[default]
    Full,
    Window,
    Off,
}

/// Por que o destaque não está no modo completo (para a interface avisar).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum DegradeReason {
    #[default]
    None,
    /// O pico estimado passa do orçamento por documento, ou o Markdown passa do
    /// limite de latência.
    MemoryBudget,
    /// O documento passa do limite em que nem a janela é oferecida.
    TooLarge,
    /// A gramática não reconhece o arquivo (fração alta de bytes em ERROR).
    GrammarErrors,
    /// Reparses incrementais seguidos acima do limite de custo (a recuperação de
    /// erro embrulhou o arquivo e o incremental não reaproveita nada): janela
    /// até o usuário parar de digitar, quando o modo completo é tentado de novo.
    SlowReparse,
}

#[derive(Clone, Copy, Debug)]
pub struct HighlightBudget {
    /// Pico estimado máximo por documento no modo completo.
    pub per_document: usize,
    /// Limite de latência do Markdown no modo completo (independe da memória).
    pub markdown_full_limit: usize,
    /// Acima disto, nem a janela: destaque desligado.
    pub window_limit: usize,
    /// Margem parseada antes e depois do viewport no modo janela.
    pub window_margin: usize,
    /// Fração de bytes em ERROR, ao abrir, a partir da qual o destaque é
    /// desligado para o documento.
    pub error_fraction_limit: f64,
    /// Volta a um modo melhor só abaixo de `limite × (1 − histerese)`.
    pub hysteresis: f64,
    /// Reparse incremental (linguagem principal) considerado lento.
    pub slow_reparse: Duration,
    /// Reparses lentos seguidos que levam ao modo janela.
    pub slow_reparse_count: u32,
    /// Ociosidade antes de tentar o modo completo de novo; dobra a cada nova
    /// degradação, até `slow_retry_max`.
    pub slow_retry_idle: Duration,
    pub slow_retry_max: Duration,
}

impl Default for HighlightBudget {
    fn default() -> Self {
        Self {
            per_document: 192 * MIB,
            markdown_full_limit: 256 * KIB,
            window_limit: 128 * MIB,
            window_margin: 32 * KIB,
            error_fraction_limit: 0.5,
            hysteresis: 0.1,
            slow_reparse: Duration::from_millis(100),
            slow_reparse_count: 5,
            slow_retry_idle: Duration::from_secs(2),
            slow_retry_max: Duration::from_secs(60),
        }
    }
}

/// Fator pico ÷ texto com edição, medido no T4 (cenário B, pior execução).
pub fn peak_factor(language: LanguageId) -> usize {
    match language {
        LanguageId::Markdown => 160,
        _ => 47,
    }
}

pub fn estimated_peak(language: LanguageId, bytes: usize) -> usize {
    bytes.saturating_mul(peak_factor(language))
}

impl HighlightBudget {
    /// Maior documento aceito no modo completo.
    pub fn full_limit(&self, language: LanguageId) -> usize {
        let by_memory = self.per_document / peak_factor(language);
        match language {
            LanguageId::Markdown => by_memory.min(self.markdown_full_limit),
            _ => by_memory,
        }
    }

    /// Modo para um documento de `bytes`, partindo de `current` (histerese: só
    /// melhora quando fica claramente abaixo do limite).
    pub fn mode_for(
        &self,
        language: LanguageId,
        bytes: usize,
        current: Option<HighlightMode>,
    ) -> (HighlightMode, DegradeReason) {
        let shrink = |limit: usize| (limit as f64 * (1.0 - self.hysteresis)) as usize;
        let full = self.full_limit(language);
        let window = self.window_limit;
        let full_ok = match current {
            Some(HighlightMode::Full) | None => bytes <= full,
            _ => bytes <= shrink(full),
        };
        if full_ok {
            return (HighlightMode::Full, DegradeReason::None);
        }
        let window_ok = match current {
            Some(HighlightMode::Off) => bytes <= shrink(window),
            _ => bytes <= window,
        };
        if window_ok {
            (HighlightMode::Window, DegradeReason::MemoryBudget)
        } else {
            (HighlightMode::Off, DegradeReason::TooLarge)
        }
    }

    /// Janela parseada no modo janela: o viewport com margem dos dois lados,
    /// alinhada a inícios de linha quando isso não a faz crescer demais.
    /// `line_start(byte)` devolve o início da linha que contém `byte`.
    pub fn window_for(
        &self,
        viewport: &Range<usize>,
        doc_len: usize,
        line_start: impl Fn(usize) -> usize,
    ) -> Range<usize> {
        let start = viewport.start.min(doc_len).saturating_sub(self.window_margin);
        let end = viewport.end.min(doc_len).saturating_add(self.window_margin).min(doc_len);
        // Alinhar o início a uma linha dá contexto melhor ao parser; numa linha
        // gigante, mantém o corte em bytes para a janela não virar o documento.
        let aligned = line_start(start);
        let start = if start - aligned <= self.window_margin { aligned } else { start };
        start..end.max(start)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn small_documents_are_full() {
        let budget = HighlightBudget::default();
        for language in LanguageId::ALL_HOSTS {
            assert_eq!(budget.mode_for(language, 100 * KIB, None).0, HighlightMode::Full);
        }
    }

    #[test]
    fn limits_follow_the_memory_budget() {
        let budget = HighlightBudget::default();
        // 192 MiB ÷ 47 ≈ 4,09 MiB para código; Markdown limitado pela latência.
        assert_eq!(budget.full_limit(LanguageId::Rust), 192 * MIB / 47);
        assert_eq!(budget.full_limit(LanguageId::Markdown), 256 * KIB);
        assert_eq!(budget.mode_for(LanguageId::Rust, 4 * MIB, None).0, HighlightMode::Full);
        assert_eq!(
            budget.mode_for(LanguageId::Rust, 5 * MIB, None),
            (HighlightMode::Window, DegradeReason::MemoryBudget)
        );
        assert_eq!(budget.mode_for(LanguageId::Markdown, MIB, None).0, HighlightMode::Window);
        assert_eq!(
            budget.mode_for(LanguageId::Rust, 200 * MIB, None),
            (HighlightMode::Off, DegradeReason::TooLarge)
        );
        assert!(estimated_peak(LanguageId::Rust, budget.full_limit(LanguageId::Rust)) <= 192 * MIB);
    }

    #[test]
    fn hysteresis_avoids_flapping_near_the_limit() {
        let budget = HighlightBudget::default();
        let limit = budget.full_limit(LanguageId::Rust);
        let (mode, _) = budget.mode_for(LanguageId::Rust, limit + 1, Some(HighlightMode::Full));
        assert_eq!(mode, HighlightMode::Window);
        // Apagar um byte não volta ao modo completo…
        let (mode, _) = budget.mode_for(LanguageId::Rust, limit - 1, Some(HighlightMode::Window));
        assert_eq!(mode, HighlightMode::Window);
        // …só ficar 10% abaixo do limite.
        let (mode, _) = budget.mode_for(LanguageId::Rust, limit * 8 / 10, Some(HighlightMode::Window));
        assert_eq!(mode, HighlightMode::Full);
    }

    #[test]
    fn window_is_aligned_to_lines_but_bounded_on_giant_lines() {
        let budget = HighlightBudget { window_margin: 100, ..HighlightBudget::default() };
        // Linhas a cada 50 bytes: o início é alinhado.
        let window = budget.window_for(&(1_000..1_200), 10_000, |b| b / 50 * 50);
        assert_eq!(window, 900..1_300);
        // Uma linha só: não alinha ao byte 0.
        let window = budget.window_for(&(5_000..5_200), 10_000, |_| 0);
        assert_eq!(window, 4_900..5_300);
        // Fim do documento.
        let window = budget.window_for(&(9_950..10_000), 10_000, |b| b);
        assert_eq!(window, 9_850..10_000);
    }
}
