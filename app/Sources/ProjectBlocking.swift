// Bloco 8, P8: vagas reais para chamadas ao volume que podem ficar presas (ADR 0006,
// seção 7, item 6; investigação P7, docs/benchmarks/bloco-8-p7-listagens-presas.md).
//
// - Uma chamada presa no kernel não pode ser interrompida (P7): ela segura uma thread e
//   descritores até o sistema responder. Por isso cada operação que pode ficar presa
//   (listagem, abertura kqueue de pasta, criação do fluxo FSEvents, conferência da raiz)
//   só começa com uma VAGA e com os DESCRITORES TEMPORÁRIOS reservados, e a vaga e a
//   reserva só voltam quando a chamada termina de fato. Tempo limite não é cancelamento.
// - Dois níveis: por montagem e no app inteiro, com folga para montagens que ainda não
//   têm vaga ocupada (nenhum volume preso monopoliza o app). Conferências têm vagas
//   próprias, que as listagens nunca ocupam.
// - Sem vaga: o pedido espera na lista da montagem, sem thread e sem descritor.
// - O registro é só contagem em memória, com uma trava curta: nenhuma chamada ao sistema
//   acontece sob a trava, e pedir uma vaga nunca espera (concede ou enfileira).
// - A entrada é de uma MONTAGEM (não de um volume): é lacrada quando a montagem termina e
//   continua contando no teto global até a última chamada dela terminar. Uma montagem
//   nova, com ou sem UUID, recebe entrada nova.

import AppKit
import Darwin

/// Limites (provisórios: ver `ProjectExplorerProvisional`).
struct ProjectBlockingLimits: Sendable {
    /// Vagas de operação por montagem.
    var perMount: Int
    /// Vagas de operação no app inteiro.
    var global: Int
    /// Parte do teto global reservada a montagens sem vaga em uso.
    var headroom: Int
    /// Vagas de conferência da raiz no app inteiro (1 por montagem).
    var checks: Int
    /// Descritores temporários das operações e das conferências.
    var operationDescriptors: Int
    var checkDescriptors: Int
}

/// Custo em descritores temporários de cada operação (medido no código; P8).
enum ProjectBlockingCost {
    /// Listagem: cópia da pasta conferida + pasta atual + 1 (descida, `fdopendir` ou a
    /// reabertura de `read_verified`).
    static let listing = 3
    /// Abertura do descritor kqueue de uma pasta (vira o observador se der certo).
    static let folderWatch = 1
    /// Conferência da raiz: o candidato + uma segunda abertura na readoção.
    static let check = 2
    /// Criação do fluxo FSEvents com `WatchRoot`: 1 kqueue + 1 por componente até `/`,
    /// com margem (P1: 3 em `/`, 6 em `~`, 13 oito níveis abaixo; P4: profundidade + 4).
    static func fsevents(path: Data) -> Int {
        path.split(separator: UInt8(ascii: "/")).count + 4
    }
}

/// `operation`: listagem, abertura kqueue e fluxo FSEvents do explorador. `index`: listagem
/// do índice (ADR 0007, E3), nas mesmas vagas e limites das operações, com a prioridade
/// do explorador e a vez garantida (seção 7.1). `check`: conferência da raiz.
enum ProjectBlockingKind: Sendable { case operation, check, index }

/// Prioridade do explorador sobre o índice (ADR 0007, seção 7.1) e montagem travada
/// (seção 7.2).
enum ProjectIndexFairness {
    /// Preterições consecutivas do índice antes da vez garantida (provisório, seção 10).
    static let maxSkips = 4
    /// Operação acima disto, sem retorno, trava a montagem para o índice (o limite de
    /// lentidão do ADR 0006, seção 7, item 6).
    static let stalledAfter = ProjectExplorerTiming.slowListing
}

/// Uma montagem (a entrada do registro). Identificada pela montagem, nunca reaproveitada
/// depois de lacrada.
final class ProjectMount: @unchecked Sendable, CustomStringConvertible {
    let serial: UInt64
    let fsid: (Int32, Int32)
    let mountPoint: Data
    fileprivate(set) var sealed = false
    fileprivate var operationsInUse = 0
    fileprivate var operationDescriptors = 0
    fileprivate var checksInUse = 0
    fileprivate var waitingOperations: [ProjectBlockingRegistry.Pending] = []
    fileprivate var waitingChecks: [ProjectBlockingRegistry.Pending] = []
    fileprivate var persistentFSEvents = 0
    fileprivate var users = 0
    /// Preterições consecutivas do índice nesta montagem (seção 7.1).
    fileprivate var indexSkips = 0
    /// Início de cada operação em execução (chegada → horário), para a montagem travada
    /// (seção 7.2).
    fileprivate var runningSince: [UInt64: Double] = [:]

    fileprivate init(serial: UInt64, fsid: (Int32, Int32), mountPoint: Data) {
        self.serial = serial
        self.fsid = fsid
        self.mountPoint = mountPoint
    }

    var description: String { "montagem \(serial) (\(String(decoding: mountPoint, as: UTF8.self)))" }
}

/// Estado de uma operação pedida (para a interface).
enum ProjectBlockingPhase: Sendable, Equatable {
    case waiting(since: Double)
    case running(since: Double)
}

final class ProjectBlockingRegistry: @unchecked Sendable {
    static let shared = ProjectBlockingRegistry(limits: ProjectExplorerProvisional.blocking)

    struct Pending {
        let arrival: UInt64
        let kind: ProjectBlockingKind
        let cost: Int
        let owner: ObjectIdentifier
        let ownerCap: Int
        let since: Double
        let run: @Sendable () -> Void
        /// O pedido saiu da espera sem rodar (montagem lacrada, projeto encerrado).
        let dropped: (@Sendable () -> Void)?
    }

    private(set) var limits: ProjectBlockingLimits
    private let lock = NSLock()
    private var mounts: [UInt64: ProjectMount] = [:]
    private var nextSerial: UInt64 = 1
    private var arrivals: UInt64 = 0
    private var operations = 0
    private var operationDescriptors = 0
    private var checks = 0
    private var checkDescriptors = 0
    private var ownerInUse: [ObjectIdentifier: Int] = [:]
    // Instrumentação.
    private var maxHold = 0.0
    private var maxHoldCPU = 0.0
    private var peakOperations = 0
    private var peakDescriptors = 0
    private var indexGrants = 0
    private var maxIndexSkips = 0
    private var unmountObserver: NSObjectProtocol?

    init(limits: ProjectBlockingLimits) {
        self.limits = limits
        // A montagem terminou: lacra a entrada (só o caminho; nada toca no volume).
        unmountObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: nil) { [weak self] n in
            guard let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let path = url.withUnsafeFileSystemRepresentation { $0.map { Data(bytes: $0, count: strlen($0)) } } ?? Data()
            self?.sealMounts(at: path)
        }
    }

    /// Só para testes: troca os limites (com nada em uso).
    func setLimitsForTests(_ l: ProjectBlockingLimits) { lock.withLock { limits = l } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        let t0 = ProcessInfo.processInfo.systemUptime
        let c0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let r = body()
        // Trabalho sob a trava (tempo de CPU da thread) e tempo de relógio, que inclui a
        // thread suspensa pelo sistema enquanto segura a trava.
        maxHoldCPU = max(maxHoldCPU, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - c0) / 1e9)
        maxHold = max(maxHold, ProcessInfo.processInfo.systemUptime - t0)
        lock.unlock()
        return r
    }

    // MARK: Montagens

    /// A montagem que contém `path`, pela tabela de montagens (`getfsstat` com
    /// `MNT_NOWAIT`: não toca no volume, não pode ficar presa). Reaproveita a entrada não
    /// lacrada da mesma montagem; lacra as entradas cujas montagens sumiram da tabela.
    func mount(for path: Data) -> ProjectMount {
        let table = Self.mountTable()
        var best: (fsid: (Int32, Int32), point: Data)?
        for m in table where Self.contains(m.point, path) && m.point.count >= (best?.point.count ?? -1) { best = m }
        let key = best ?? ((0, 0), Data("/".utf8))
        return locked {
            for m in mounts.values where !m.sealed && !table.contains(where: { $0.fsid == m.fsid && $0.point == m.mountPoint }) {
                m.sealed = true
            }
            if let m = mounts.values.first(where: { !$0.sealed && $0.fsid == key.fsid && $0.mountPoint == key.point }) {
                m.users += 1
                return m
            }
            let m = ProjectMount(serial: nextSerial, fsid: key.fsid, mountPoint: key.point)
            nextSerial += 1
            m.users = 1
            mounts[m.serial] = m
            return m
        }
    }

    /// Quem usava a montagem deixou de usar (projeto encerrado).
    func release(_ m: ProjectMount) {
        locked {
            m.users -= 1
            removeIfIdle(m)
        }
    }

    /// A montagem terminou (`REVOKE`, volume indisponível, desmontagem): a entrada não
    /// recebe mais operações, mas continua contando até as chamadas dela terminarem.
    func seal(_ m: ProjectMount) {
        let dropped: [Pending] = locked {
            if m.sealed && m.waitingOperations.isEmpty && m.waitingChecks.isEmpty { return [] }
            m.sealed = true
            // A montagem acabou: o que esperava vaga não roda; quem pediu é avisado.
            let w = m.waitingOperations + m.waitingChecks
            m.waitingOperations.removeAll()
            m.waitingChecks.removeAll()
            removeIfIdle(m)
            return w
        }
        for p in dropped { p.dropped?() }
    }

    func sealMounts(at path: Data) {
        let targets = locked { mounts.values.filter { !$0.sealed && $0.mountPoint == path } }
        for m in targets { seal(m) }
    }

    private func removeIfIdle(_ m: ProjectMount) {
        if m.users <= 0 && m.operationsInUse == 0 && m.checksInUse == 0 && m.waitingOperations.isEmpty
            && m.waitingChecks.isEmpty && m.persistentFSEvents == 0 {
            mounts[m.serial] = nil
        }
    }

    static func contains(_ point: Data, _ path: Data) -> Bool {
        if point == Data("/".utf8) { return path.first == UInt8(ascii: "/") }
        return path == point || (path.starts(with: point) && path.count > point.count && path[path.startIndex + point.count] == UInt8(ascii: "/"))
    }

    static func mountTable() -> [(fsid: (Int32, Int32), point: Data)] {
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        guard n > 0 else { return [] }
        let capacity = Int(n) + 4
        let buf = UnsafeMutablePointer<statfs>.allocate(capacity: capacity)
        defer { buf.deallocate() }
        let got = getfsstat(buf, Int32(capacity * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        guard got > 0 else { return [] }
        return (0..<Int(got)).map { i in
            var s = buf[i]
            let point = withUnsafeBytes(of: &s.f_mntonname) { raw -> Data in
                let p = raw.bindMemory(to: CChar.self).baseAddress!
                return Data(bytes: p, count: strlen(p))
            }
            return ((s.f_fsid.val.0, s.f_fsid.val.1), point)
        }
    }

    // MARK: Vagas

    /// Pede uma vaga. `run` roda numa thread própria assim que houver vaga e reserva de
    /// descritores; ao terminar, ela devolve as duas (só então). Devolve falso se a
    /// montagem está lacrada (nada é feito).
    @discardableResult
    func submit(_ m: ProjectMount, kind: ProjectBlockingKind, cost: Int, owner: AnyObject, ownerCap: Int = .max,
                dropped: (@Sendable () -> Void)? = nil, run: @escaping @Sendable () -> Void) -> Bool {
        let toStart: [(ProjectMount, Pending)]? = locked {
            if m.sealed { return nil }
            arrivals += 1
            let p = Pending(arrival: arrivals, kind: kind, cost: cost, owner: ObjectIdentifier(owner), ownerCap: ownerCap,
                            since: ProcessInfo.processInfo.systemUptime, run: run, dropped: dropped)
            switch kind {
            case .operation, .index: m.waitingOperations.append(p)
            case .check: m.waitingChecks.append(p)
            }
            return grantLocked()
        }
        guard let toStart else { return false }
        for (mount, p) in toStart { start(mount, p) }
        return true
    }

    /// Retira os pedidos ainda sem vaga de quem pediu (projeto encerrado). As que já
    /// estão rodando terminam e devolvem a vaga sozinhas.
    func cancelWaiting(owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        let (toStart, dropped): ([(ProjectMount, Pending)], [Pending]) = locked {
            var gone: [Pending] = []
            for m in mounts.values {
                gone += m.waitingOperations.filter { $0.owner == id } + m.waitingChecks.filter { $0.owner == id }
                m.waitingOperations.removeAll { $0.owner == id }
                m.waitingChecks.removeAll { $0.owner == id }
                removeIfIdle(m)
            }
            return (grantLocked(), gone)
        }
        for p in dropped { p.dropped?() }
        for (mount, p) in toStart { start(mount, p) }
    }

    /// Quantos pedidos de `owner` esperam vaga.
    func waitingCount(owner: AnyObject) -> Int {
        let id = ObjectIdentifier(owner)
        return locked { mounts.values.reduce(0) { $0 + $1.waitingOperations.filter { $0.owner == id }.count } }
    }

    private func start(_ m: ProjectMount, _ p: Pending) {
        let t = Thread { [self] in
            p.run()
            finished(m, p)
        }
        t.stackSize = 512 * 1024
        t.name = p.kind == .check ? "dev.orka.projeto.conferencia" : p.kind == .index ? "dev.orka.projeto.indice" : "dev.orka.projeto.operacao"
        t.start()
    }

    private func finished(_ m: ProjectMount, _ p: Pending) {
        let toStart: [(ProjectMount, Pending)] = locked {
            switch p.kind {
            case .operation, .index:
                m.runningSince[p.arrival] = nil
                m.operationsInUse -= 1
                m.operationDescriptors -= p.cost
                operations -= 1
                operationDescriptors -= p.cost
            case .check:
                m.checksInUse -= 1
                checks -= 1
                checkDescriptors -= p.cost
            }
            ownerInUse[p.owner, default: 1] -= 1
            if ownerInUse[p.owner] == 0 { ownerInUse[p.owner] = nil }
            removeIfIdle(m)
            return grantLocked()
        }
        for (mount, q) in toStart { start(mount, q) }
    }

    /// Concede o que couber (sob a trava). Primeiro as montagens sem vaga em uso, depois
    /// as demais, por ordem de chegada. Conferências e operações têm contas separadas.
    private func grantLocked() -> [(ProjectMount, Pending)] {
        var out: [(ProjectMount, Pending)] = []
        // Conferências: 1 por montagem, teto global, descritores próprios.
        for m in mounts.values.sorted(by: { ($0.waitingChecks.first?.arrival ?? .max) < ($1.waitingChecks.first?.arrival ?? .max) }) {
            guard let p = m.waitingChecks.first, m.checksInUse == 0, checks < limits.checks,
                  checkDescriptors + p.cost <= limits.checkDescriptors else { continue }
            m.waitingChecks.removeFirst()
            m.checksInUse += 1
            checks += 1
            checkDescriptors += p.cost
            ownerInUse[p.owner, default: 0] += 1
            out.append((m, p))
        }
        // Operações.
        var progressed = true
        while progressed {
            progressed = false
            let candidates = mounts.values.filter { !$0.waitingOperations.isEmpty }.sorted {
                let a = ($0.operationsInUse == 0 ? 0 : 1, $0.waitingOperations[0].arrival)
                let b = ($1.operationsInUse == 0 ? 0 : 1, $1.waitingOperations[0].arrival)
                return a < b
            }
            for m in candidates {
                guard let idx = pickOperation(m) else { continue }
                let p = m.waitingOperations[idx]
                if !canGrantOperation(m, cost: p.cost) { continue }
                m.waitingOperations.remove(at: idx)
                m.runningSince[p.arrival] = ProcessInfo.processInfo.systemUptime
                noteGrant(m, p)
                m.operationsInUse += 1
                m.operationDescriptors += p.cost
                operations += 1
                operationDescriptors += p.cost
                ownerInUse[p.owner, default: 0] += 1
                peakOperations = max(peakOperations, operations)
                peakDescriptors = max(peakDescriptors, operationDescriptors + checkDescriptors)
                out.append((m, p))
                progressed = true
                break // reavalia a ordem: montagens sem vaga voltam à frente
            }
        }
        return out
    }

    /// Qual pedido da montagem recebe a próxima vaga (ADR 0007, seções 7.1 e 7.2):
    /// - o explorador vem primeiro;
    /// - com o índice preterido `maxSkips` vezes seguidas, a vaga é dele;
    /// - nenhuma vaga de índice enquanto alguma operação da montagem passa de
    ///   `stalledAfter` sem retorno (a vez garantida também não vale aí).
    private func pickOperation(_ m: ProjectMount) -> Int? {
        let eligible = { (p: Pending) in (self.ownerInUse[p.owner] ?? 0) < p.ownerCap }
        let explorer = m.waitingOperations.firstIndex { $0.kind != .index && eligible($0) }
        if !m.waitingOperations.contains(where: { $0.kind == .index }) { m.indexSkips = 0 }
        let index = mountStalled(m) ? nil : m.waitingOperations.firstIndex { $0.kind == .index && eligible($0) }
        if let i = index, m.indexSkips >= ProjectIndexFairness.maxSkips { return i }
        return explorer ?? index
    }

    /// Contagem das preterições (seção 7.1): só quando há pedido do índice esperando e
    /// pedido do explorador concorrendo. Zera quando o índice recebe a vaga e quando não há
    /// pedido do índice na fila.
    private func noteGrant(_ m: ProjectMount, _ p: Pending) {
        if p.kind == .index {
            m.indexSkips = 0
            indexGrants += 1
        } else if m.waitingOperations.contains(where: { $0.kind == .index }) && !mountStalled(m) {
            m.indexSkips += 1
            maxIndexSkips = max(maxIndexSkips, m.indexSkips)
        } else {
            m.indexSkips = 0
        }
    }

    /// Alguma operação da montagem passou de `stalledAfter` sem retorno (seção 7.2).
    private func mountStalled(_ m: ProjectMount) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return m.runningSince.values.contains { now - $0 > ProjectIndexFairness.stalledAfter }
    }

    /// Montagem travada para o índice (seção 7.2), para o adaptador e os testes.
    func isStalled(_ m: ProjectMount) -> Bool { locked { mountStalled(m) } }

    /// Reavalia as concessões (uma operação acabou de passar do limite de lentidão, ou um
    /// teste mudou o relógio).
    func regrant() {
        let toStart = locked { grantLocked() }
        for (mount, p) in toStart { start(mount, p) }
    }

    /// Instrumentação da seção 7.1 (testes).
    var indexFairness: (grants: Int, maxSkips: Int) { locked { (indexGrants, maxIndexSkips) } }

    private func canGrantOperation(_ m: ProjectMount, cost: Int) -> Bool {
        guard operations < limits.global else { return false }
        // Custo variável (FSEvents): sem caber no teto, só começa com o orçamento vazio.
        let fits = operationDescriptors + cost <= limits.operationDescriptors || operationDescriptors == 0
        guard fits else { return false }
        if m.operationsInUse == 0 { return true } // a primeira vaga da montagem: a folga é para ela
        guard m.operationsInUse < limits.perMount else { return false }
        return limits.global - (operations + 1) >= limits.headroom
    }

    // MARK: Descritores permanentes (FSEvents)

    /// O fluxo FSEvents foi criado: os descritores dele ficam enquanto o fluxo existir
    /// (fora dos tetos das operações presas; registrados para a contabilidade).
    func addPersistentFSEvents(_ m: ProjectMount, _ n: Int) { locked { m.persistentFSEvents += n } }
    func removePersistentFSEvents(_ m: ProjectMount, _ n: Int) {
        locked {
            m.persistentFSEvents -= n
            removeIfIdle(m)
        }
    }

    // MARK: Instrumentação (testes)

    struct Snapshot {
        var operations = 0, operationDescriptors = 0, checks = 0, checkDescriptors = 0
        var mounts: [(serial: UInt64, point: Data, sealed: Bool, operations: Int, waiting: Int, checks: Int, waitingChecks: Int, persistentFSEvents: Int)] = []
        var maxLockHold = 0.0
        var maxLockHoldCPU = 0.0
        var peakOperations = 0
        var peakDescriptors = 0
    }

    var snapshot: Snapshot {
        locked {
            Snapshot(operations: operations, operationDescriptors: operationDescriptors, checks: checks, checkDescriptors: checkDescriptors,
                     mounts: mounts.values.sorted { $0.serial < $1.serial }.map {
                         ($0.serial, $0.mountPoint, $0.sealed, $0.operationsInUse, $0.waitingOperations.count, $0.checksInUse, $0.waitingChecks.count, $0.persistentFSEvents)
                     },
                     maxLockHold: maxHold, maxLockHoldCPU: maxHoldCPU, peakOperations: peakOperations, peakDescriptors: peakDescriptors)
        }
    }

    func resetInstrumentationForTests() { locked { maxHold = 0; maxHoldCPU = 0; peakOperations = operations; peakDescriptors = operationDescriptors + checkDescriptors; indexGrants = 0; maxIndexSkips = 0 } }
}
