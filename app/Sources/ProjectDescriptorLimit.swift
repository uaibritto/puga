// Bloco 8, P9: limite flexível de descritores no lançamento (ADR 0006, seção 6.2; decisão do
// fundador em 2026-11-28, com evidência em docs/benchmarks/bloco-8-p9-limite-descritores.md).
//
// - O Puga.app aberto pelo Finder recebe 256 (P1), abaixo da reserva provisória de 265: o
//   orçamento do kqueue seria 0 e uma dúzia de projetos esgotaria o processo (P9).
// - No lançamento, o limite FLEXÍVEL é elevado para o valor provisório
//   (`ProjectExplorerProvisional.descriptorSoftLimit`, 2.048). O limite rígido nunca é
//   alterado, e um limite flexível já maior nunca é reduzido.
// - Se o rígido for menor que o pedido, ou o sistema recusar, nada é contornado: o app segue
//   com o limite recebido (o orçamento do kqueue é calculado sobre o limite efetivo real), e
//   o resultado fica registrado (aqui e no log do sistema), sem dados de projeto.

import Darwin
import os

enum ProjectDescriptorLimit {
    enum Outcome: Equatable, Sendable {
        /// Elevado para o valor pedido.
        case raised
        /// O limite recebido já era igual ou maior: nada feito.
        case alreadyEnough
        /// O limite rígido é menor que o pedido: não tentado.
        case hardLimitTooLow
        /// O sistema recusou (`errno`).
        case refused(Int32)
    }

    struct Record: Sendable {
        var receivedSoft: UInt64
        var receivedHard: UInt64
        var requested: UInt64
        var finalSoft: UInt64
        var finalHard: UInt64
        var outcome: Outcome
    }

    /// Resultado da elevação feita no lançamento (nil antes dela).
    nonisolated(unsafe) private(set) static var record: Record?

    private static let log = Logger(subsystem: "dev.orka.Orka", category: "descritores")

    static func current() -> (soft: UInt64, hard: UInt64) {
        var r = rlimit()
        getrlimit(RLIMIT_NOFILE, &r)
        return (UInt64(r.rlim_cur), UInt64(r.rlim_max))
    }

    /// Chamado no início do lançamento, antes de qualquer descritor de projeto. Nunca impede
    /// a inicialização.
    @discardableResult
    static func applyAtLaunch(requested: UInt64 = ProjectExplorerProvisional.descriptorSoftLimit) -> Record {
        let received = current()
        let outcome: Outcome
        if received.soft >= requested {
            outcome = .alreadyEnough
        } else if requested > received.hard {
            outcome = .hardLimitTooLow
        } else {
            var r = rlimit(rlim_cur: rlim_t(requested), rlim_max: rlim_t(received.hard))
            outcome = setrlimit(RLIMIT_NOFILE, &r) == 0 ? .raised : .refused(errno)
        }
        let final = current()
        let rec = Record(receivedSoft: received.soft, receivedHard: received.hard, requested: requested,
                         finalSoft: final.soft, finalHard: final.hard, outcome: outcome)
        record = rec
        switch outcome {
        case .raised, .alreadyEnough:
            log.info("limite de descritores: recebido \(received.soft, privacy: .public), em uso \(final.soft, privacy: .public)")
        case .hardLimitTooLow:
            log.notice("limite de descritores não elevado: rígido \(received.hard, privacy: .public) menor que \(requested, privacy: .public); em uso \(final.soft, privacy: .public)")
        case .refused(let e):
            log.error("limite de descritores não elevado: o sistema recusou (\(e, privacy: .public)); em uso \(final.soft, privacy: .public)")
        }
        return rec
    }
}
