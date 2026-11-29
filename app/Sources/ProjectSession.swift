// Bloco 8, P3: camada Swift fina sobre a fronteira do projeto (ADR 0006; ADR 0002).
//
// - É o único arquivo do app que usa os tipos gerados do projeto (ProjectRoot,
//   ProjectModel, ProjectListing, ProjectBudget). O resto do app usa os tipos daqui.
// - Nenhuma regra do núcleo é refeita aqui: reconciliação, geração, orçamento, identidade
//   da raiz e descarte de resultados obsoletos são do Rust. Esta camada só agenda o
//   trabalho, converte tipos e entrega à thread principal.
// - Fora da thread principal: abrir e conferir a raiz (um volume que não responde pode
//   prender a chamada), listar (fila de listagens, com limite de concorrência dado por
//   quem cria a sessão) e aplicar os resultados (fila de trabalho, serial). A thread
//   principal só recebe mudanças já convertidas e consulta o modelo.
// - Nomes e caminhos ficam em `Data` (bytes, RB4). `displayName` é só para exibir,
//   nunca chave.
// - Sem callback do Rust para o Swift: quem conduz as listagens é esta camada, e a
//   entrega à interface passa pela fila principal (ADR 0002: reencaminhar à MainActor).
// - Privacidade (§5.2): os caminhos de evento só passam pelo núcleo; nada é guardado.

import Foundation

// MARK: - Tipos do app

struct ProjectFolderID: Hashable, Sendable {
    let raw: UInt32
    static let root = ProjectFolderID(raw: 0)
}

struct ProjectEntry: Hashable, Sendable {
    enum Kind: Sendable { case folder, file, symlink, other }
    /// Bytes do sistema de arquivos: a chave.
    let name: Data
    let kind: Kind
    let fileID: UInt64
    /// Classificação pelas regras de exclusão (ADR 0007, Q5), calculada no núcleo.
    var exclusion: ProjectExclusion = .none
    /// Regra que decidiu a classificação (dica e VoiceOver).
    var rule: ProjectExclusionRule?
    /// Texto exibido, derivado dos bytes (nunca usado para procurar um item).
    var displayName: String { String(decoding: name, as: UTF8.self) }
}

/// Classificação de uma entrada (ADR 0007, Q5): exclusão visual (esmaecida) e de
/// indexação. Os ocultados pelo Puga (`.git`, `.DS_Store`, D4) vêm do núcleo.
enum ProjectExclusion: Hashable, Sendable {
    case none
    /// Incluída por uma negação: sem marca.
    case included
    /// Excluída por regra.
    case excluded
    /// Dentro de uma pasta excluída.
    case excludedInherited
    case hiddenByPuga

    var isExcluded: Bool { self == .excluded || self == .excludedInherited }
}

/// Regra de exclusão para a interface: o `.gitignore` (caminho relativo à raiz), a linha
/// e o padrão, como no arquivo.
struct ProjectExclusionRule: Hashable, Sendable {
    let source: String
    let line: UInt32
    let pattern: String
}

enum ProjectListError: Equatable, Sendable {
    case permissionDenied, notFound, notADirectory, volumeUnavailable, notVerified
    case io(Int32)
}

enum ProjectObservation: Equatable, Sendable { case byStream, observed, notObserved }

struct ProjectFolderState: Equatable, Sendable {
    let known: Bool
    let listed: Bool
    let expanded: Bool
    /// Marcada para reler ou com releitura em andamento.
    let verifying: Bool
    let error: ProjectListError?
    let observation: ProjectObservation?
    let entryCount: Int
}

struct ProjectRename: Equatable, Sendable { let from: Data; let to: Data }

struct ProjectFolderChange: Equatable, Sendable {
    let folder: ProjectFolderID
    let firstListing: Bool
    let created: [Data]
    let removed: [Data]
    let renamed: [ProjectRename]
    let replaced: [Data]
}

struct ProjectChangeSet: Equatable, Sendable {
    let folders: [ProjectFolderChange]
    let moved: [ProjectFolderID]
    let dropped: [ProjectFolderID]
    /// Pastas em que a classificação de alguma entrada mudou (ADR 0007, Q5).
    var reclassified: [ProjectFolderID] = []
    let errors: [ProjectFolderID: ProjectListError]
    let discarded: Int
}

enum ProjectRootState: Equatable, Sendable {
    case found(path: Data, moved: Bool)
    case replaced(path: Data)
    case notFound(path: Data)
    case volumeGone
    case unverifiable(path: Data, code: Int32)
    /// A conferência passou do tempo limite (C4): "O volume não responde". A árvore deixa
    /// de ser apresentada como atual (fica "verificando", sem novas listagens), o modelo
    /// não é apagado e nada é tratado como exclusão.
    case notResponding
}

/// Resumo das listagens pendentes de um projeto (P8).
struct ProjectBlockingSummary: Equatable, Sendable {
    var running = 0
    /// Em execução há mais que o limite de lentidão.
    var slow = 0
    /// Esperando vaga.
    var waiting = 0
    /// A conferência da raiz espera vaga.
    var checkWaiting = false
}

enum ProjectBroadKind: Equatable, Sendable { case systemRoot, home, volumeRoot, container }

enum ProjectOpenError: Error, Equatable, Sendable {
    case notADirectory, notFound, permissionDenied
    case other(Int32)
    /// A raiz abriu, mas a primeira conferência não a encontrou.
    case notVerified(ProjectRootState)
}

enum ProjectSessionError: Error, Equatable, Sendable {
    case notOpen, closed, unknownFolder, noSuchEntry, notExpandable, root, malformed
}

// MARK: - Orçamento (um no app inteiro)

/// Orçamento dos observadores das pastas amplas. A reserva é de quem cria (valores
/// provisórios, C3): esta camada não escolhe nenhum número.
final class ProjectDescriptorBudget: Sendable {
    fileprivate let core: ProjectBudget

    init(capacity: UInt64) {
        core = ProjectBudget(capacity: capacity)
    }

    /// Capacidade calculada pela fórmula do núcleo com o limite efetivo atual.
    convenience init(reserve: UInt64) {
        self.init(capacity: descriptorKqueueBudget(effectiveLimit: descriptorEffectiveLimit(), reserve: reserve))
    }

    var capacity: UInt64 { core.capacity() }
    var inUse: UInt64 { core.inUse() }
}

// MARK: - Conversões (só tipos e formatos empacotados)

enum ProjectPacking {
    static func pack(_ names: [Data]) -> Data {
        var out = Data()
        out.reserveCapacity(names.reduce(0) { $0 + 4 + $1.count })
        for n in names {
            var len = UInt32(n.count).littleEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(n)
        }
        return out
    }

    static func names(_ d: Data) -> [Data] {
        var out: [Data] = []
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var i = 0
            while i + 4 <= raw.count {
                let len = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)))
                guard i + 4 + len <= raw.count else { return }
                out.append(Data(raw[(i + 4)..<(i + 4 + len)]))
                i += 4 + len
            }
        }
        return out
    }

    static func entries(_ d: Data) -> [ProjectEntry] {
        var out: [ProjectEntry] = []
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var i = 0
            while i + 13 <= raw.count {
                let kind: ProjectEntry.Kind
                switch raw[i] {
                case 0: kind = .folder
                case 1: kind = .file
                case 2: kind = .symlink
                default: kind = .other
                }
                let id = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i + 1, as: UInt64.self))
                let len = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i + 9, as: UInt32.self)))
                guard i + 13 + len <= raw.count else { return }
                out.append(ProjectEntry(name: Data(raw[(i + 13)..<(i + 13 + len)]), kind: kind, fileID: id))
                i += 13 + len
            }
        }
        return out
    }

    /// Entradas classificadas (ADR 0007): tipo, classificação, identificador, índice da
    /// regra e nome (formato do `pack` da fronteira).
    static func classifiedEntries(_ fe: FolderEntries) -> [ProjectEntry] {
        let rules: [ProjectExclusionRule] = fe.rules.map { r in
            var source = names(r.dir).map { String(decoding: $0, as: UTF8.self) }
            source.append(".gitignore")
            return ProjectExclusionRule(source: source.joined(separator: "/"), line: r.line, pattern: String(decoding: r.text, as: UTF8.self))
        }
        var out: [ProjectEntry] = []
        fe.entries.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var i = 0
            while i + 18 <= raw.count {
                let kind: ProjectEntry.Kind
                switch raw[i] {
                case 0: kind = .folder
                case 1: kind = .file
                case 2: kind = .symlink
                default: kind = .other
                }
                let exclusion: ProjectExclusion
                switch raw[i + 1] {
                case 1: exclusion = .included
                case 2: exclusion = .excluded
                case 3: exclusion = .excludedInherited
                case 4: exclusion = .hiddenByPuga
                default: exclusion = .none
                }
                let id = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i + 2, as: UInt64.self))
                let ruleIndex = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i + 10, as: UInt32.self)))
                let len = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i + 14, as: UInt32.self)))
                guard i + 18 + len <= raw.count else { return }
                out.append(ProjectEntry(name: Data(raw[(i + 18)..<(i + 18 + len)]), kind: kind, fileID: id,
                                        exclusion: exclusion, rule: ruleIndex < rules.count ? rules[ruleIndex] : nil))
                i += 18 + len
            }
        }
        return out
    }

    static func listError(_ e: ListFailureKind) -> ProjectListError {
        switch e {
        case .permissionDenied: .permissionDenied
        case .notFound: .notFound
        case .notADirectory: .notADirectory
        case .volumeUnavailable: .volumeUnavailable
        case .notVerified: .notVerified
        case .io(let code): .io(code)
        }
    }

    static func sessionError(_ e: Error) -> ProjectSessionError {
        switch e as? ModelFailure {
        case .Closed: .closed
        case .UnknownFolder: .unknownFolder
        case .NoSuchEntry: .noSuchEntry
        case .NotExpandable: .notExpandable
        case .Root: .root
        case .Malformed, nil: .malformed
        }
    }

    static func rootState(_ s: RootStatus) -> ProjectRootState {
        switch s {
        case .found(let path, let moved): .found(path: path, moved: moved)
        case .replaced(let path): .replaced(path: path)
        case .notFound(let path): .notFound(path: path)
        case .volumeGone: .volumeGone
        case .unverifiable(let path, let code): .unverifiable(path: path, code: code)
        }
    }

    static func changes(_ c: ProjectChanges) -> ProjectChangeSet {
        ProjectChangeSet(
            folders: c.folders.map { f in
                let pairs = names(f.renamed)
                return ProjectFolderChange(
                    folder: ProjectFolderID(raw: f.folder), firstListing: f.firstListing,
                    created: names(f.created), removed: names(f.removed),
                    renamed: stride(from: 0, to: pairs.count - 1, by: 2).map { ProjectRename(from: pairs[$0], to: pairs[$0 + 1]) },
                    replaced: names(f.replaced))
            },
            moved: c.moved.map(ProjectFolderID.init(raw:)),
            dropped: c.dropped.map(ProjectFolderID.init(raw:)),
            reclassified: c.reclassified.map(ProjectFolderID.init(raw:)),
            errors: Dictionary(c.errors.map { (ProjectFolderID(raw: $0.folder), listError($0.error)) }, uniquingKeysWith: { _, b in b }),
            discarded: Int(c.discarded))
    }
}

// MARK: - Motor (fora da thread principal)

/// Filas, objetos da fronteira e adaptadores. Os objetos gerados são seguros entre
/// threads pelas travas do Rust (ADR 0002). Os adaptadores só são mexidos na fila de
/// trabalho; o estado compartilhado fica atrás de uma trava.
private final class ProjectEngine: @unchecked Sendable {
    /// Aplicação dos resultados, rodadas de releitura e adaptadores (serial).
    let work = DispatchQueue(label: "dev.orka.projeto", qos: .userInitiated)
    /// Conferências da raiz (serial): uma presa não trava as outras filas.
    let checks = DispatchQueue(label: "dev.orka.projeto.raiz", qos: .utility)
    /// Tratamento dos eventos do FSEvents e do kqueue (serial; nunca a principal).
    let events = DispatchQueue(label: "dev.orka.projeto.eventos", qos: .userInitiated)
    /// Batida da conferência da raiz (P8): só agenda e mede tempo, nunca chama o sistema,
    /// para nenhuma chamada presa atrasar a detecção de "O volume não responde" (C4).
    let timers = DispatchQueue(label: "dev.orka.projeto.batida", qos: .utility)
    /// Vagas reais para as chamadas ao volume que podem ficar presas (P8).
    let registry = ProjectBlockingRegistry.shared
    /// Limite de listagens simultâneas deste projeto (dentro das vagas da montagem).
    let listingCap: Int
    let settings: ProjectObservationSettings?

    private let lock = NSLock()
    private var pending: [ProjectListing] = []
    private var applyScheduled = false
    private var closed = false
    private var rootObject: ProjectRoot?
    private var modelObject: ProjectModel?
    /// Índice de caminhos (ADR 0007, E3): só nos projetos comuns.
    private var indexObject: ProjectPathIndex?
    /// Dono das vagas de índice no registro (uma operação de índice por projeto).
    private let indexOwner = ProjectIndexOwner()
    /// Só na fila de trabalho: há uma listagem de índice pedida e ainda sem retorno.
    private var indexBusy = false
    /// Início da execução da listagem de índice em andamento (nil: esperando vaga ou nenhuma).
    private var indexRunningSince: Double?
    private var indexRunningSerial = 0
    /// Releitura incremental do índice desde quando (limiar de 300 ms, Q11, regra 5).
    private var indexPendingSince: Double?
    private var indexListings = 0
    private var indexConcurrent = 0
    private var indexPeakConcurrent = 0
    /// Limite de entradas do índice para os testes (nil: o provisório do núcleo).
    var indexLimitForTests: UInt64?
    /// Roda antes de cada listagem do índice (testes).
    var indexListingHookForTests: (@Sendable () -> Void)?
    private var broad = false
    private var rootPathCache = Data()
    var deliverChanges: (@Sendable (ProjectChangeSet) -> Void)?
    var deliverRoot: (@Sendable (ProjectRootState) -> Void)?
    /// A conferência da raiz passou do limiar do "verificando" sem terminar (P5, C4).
    var deliverCheckSlow: (@Sendable () -> Void)?
    /// Limiar do "verificando" (ADR 0006, seção 7, item 7).
    static let verifyingThreshold = 0.3
    /// Pastas passaram a esperar releitura (P5: a interface arma o limiar de 300 ms do
    /// "verificando"). Chamado no máximo uma vez por rodada agendada.
    var deliverActivity: (@Sendable () -> Void)?
    // Ritmo das releituras vindas de avisos.
    private var pumpScheduled = false
    private var lastPump = 0.0
    /// Sem novas listagens: raiz sem resposta, perdida ou com o volume fora.
    private var suspended = false
    // Conferência da raiz: no máximo uma pendente (C4), aguardando vaga ou em execução.
    private var checkPending = false
    /// Início da EXECUÇÃO da conferência (nil enquanto ela espera vaga): o tempo limite do
    /// C4 conta só daqui (P8).
    private var checkStarted: Double?
    private var checkRequested = 0.0
    private var notRespondingReported = false
    /// Montagem da raiz no registro de vagas (refeita quando a entrada é lacrada).
    private var mountRef: ProjectMount?
    /// Fase de cada listagem pedida (aguardando vaga, em execução), para a interface.
    private var phases: [UInt32: ProjectBlockingPhase] = [:]
    /// A conferência esperou vaga além do limiar (P8: "Aguardando para verificar…").
    var deliverCheckWaiting: (@Sendable () -> Void)?
    /// Gancho de teste: roda na fila da conferência, antes dela (simula volume sem resposta).
    var checkHookForTests: (@Sendable () -> Void)?
    /// Roda antes de cada listagem (testes: listagem demorada, P5).
    var listingHookForTests: (@Sendable () -> Void)?
    // Adaptadores (só na fila de trabalho).
    private var fsevents: ProjectFSEventsWatcher?
    /// Descritores permanentes do fluxo FSEvents (contabilizados no registro) e geração do
    /// pedido de criação (um pedido antigo que termina tarde é descartado).
    private var fseventsCost = 0
    private var fseventsMount: ProjectMount?
    private var streamGeneration = 0
    private var folderWatchers: [UInt32: ProjectFolderWatcher] = [:]
    /// Pastas cujo descritor kqueue está sendo aberto (numa vaga).
    private var openingWatchers = Set<UInt32>()
    /// Pasta ampla: observador do `.gitignore` de cada pasta observada que tem um (ADR
    /// 0007, E2): gravações no mesmo arquivo não mudam a pasta, e o kqueue da pasta não as
    /// vê. Contado no mesmo orçamento do kqueue pelo núcleo.
    private var ruleWatchers: [UInt32: (fileID: UInt64, watcher: ProjectFolderWatcher)] = [:]
    private var openingRuleWatchers = Set<UInt32>()
    private var ruleWatcherCount = 0
    private var rootWatcher: ProjectFolderWatcher?
    private var rootWatchGeneration: UInt64 = 0
    private var timer: DispatchSourceTimer?
    // Instrumentação (testes).
    private var inFlight = 0
    private var queued = 0
    private var peak = 0
    private var applied = 0
    private var pumps = 0
    private var checksRun = 0
    private var fseventsReceived = 0
    private var eventsDiscarded = 0
    private var watcherCount = 0

    init(maxConcurrentListings: Int, settings: ProjectObservationSettings?) {
        self.settings = settings
        listingCap = max(1, maxConcurrentListings)
    }

    /// A montagem atual da raiz; uma entrada lacrada é trocada pela da montagem de agora.
    func currentMount(path: Data? = nil) -> ProjectMount {
        if let m = lock.withLock({ mountRef }), !m.sealed { return m }
        let fresh = registry.mount(for: path ?? rootPath)
        let old: ProjectMount? = lock.withLock {
            let o = mountRef
            mountRef = fresh
            return o
        }
        if let old { registry.release(old) }
        return fresh
    }

    /// A montagem terminou (`REVOKE`, volume indisponível): lacra a entrada.
    private func sealMount() {
        if let m = lock.withLock({ mountRef }) { registry.seal(m) }
    }

    /// Fase da listagem de uma pasta (nil: nenhuma pendente).
    func phase(_ folder: UInt32) -> ProjectBlockingPhase? { lock.withLock { phases[folder] } }

    /// Listagens em execução há mais de `seconds` e se a conferência espera vaga.
    func blockingSummary(slowAfter seconds: Double) -> ProjectBlockingSummary {
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock {
            var r = ProjectBlockingSummary()
            for p in phases.values {
                switch p {
                case .running(let since):
                    r.running += 1
                    if now - since >= seconds { r.slow += 1 }
                case .waiting: r.waiting += 1
                }
            }
            r.checkWaiting = checkPending && checkStarted == nil
            return r
        }
    }

    func attach(root: ProjectRoot, model: ProjectModel, broad: Bool) {
        // O índice começa ao abrir o projeto, em segundo plano, atrás do explorador na fila
        // (ADR 0007, E3, decisão do fundador). Numa pasta ampla, fica indisponível (D7).
        let index = indexLimitForTests.map { ProjectPathIndex.withLimit(broad: broad, limit: $0) } ?? ProjectPathIndex(broad: broad)
        lock.withLock {
            rootObject = root
            modelObject = model
            indexObject = index
            self.broad = broad
            rootPathCache = root.path()
        }
    }

    var index: ProjectPathIndex? { lock.withLock { indexObject } }

    // MARK: Índice (ADR 0007, E3)

    /// Pede a próxima listagem do índice, se não houver outra pendente. Roda numa vaga de
    /// índice (seção 7.1: o explorador vem primeiro, com vez garantida para o índice; 7.2:
    /// nenhuma vaga numa montagem travada). Só na fila de trabalho.
    func pumpIndex() {
        guard !indexBusy, let index, let root, !isClosed, !lock.withLock({ suspended }) else { return }
        guard let request = index.nextRequest() else { return }
        indexBusy = true
        let hook = indexListingHookForTests
        let ok = registry.submit(currentMount(), kind: .index, cost: ProjectBlockingCost.listing, owner: indexOwner, ownerCap: 1,
                                 dropped: { [self] in
                                     work.async { [self] in indexReturned(root.unavailableListing(request: request), serial: nil) }
                                 }) { [self] in
            let serial: Int = lock.withLock {
                indexRunningSerial += 1
                indexRunningSince = ProcessInfo.processInfo.systemUptime
                indexConcurrent += 1
                indexPeakConcurrent = max(indexPeakConcurrent, indexConcurrent)
                return indexRunningSerial
            }
            // Leitura presa (seção 7.2): passado o limite de lentidão, o percurso fica
            // suspenso, sem abandono e sem tentativa paralela; o índice fica incompleto.
            timers.asyncAfter(deadline: .now() + ProjectIndexFairness.stalledAfter) { [self] in
                let stuck = lock.withLock { indexRunningSerial == serial && indexRunningSince != nil }
                if stuck { index.setSuspended(suspended: true) }
            }
            hook?()
            let listing = root.list(request: request)
            lock.withLock { indexConcurrent -= 1 }
            work.async { [self] in indexReturned(listing, serial: serial) }
        }
        if !ok { indexBusy = false }
    }

    /// A listagem do índice voltou: a vaga já foi devolvida; a suspensão sai, o resultado é
    /// aplicado e o percurso continua (as pastas marcadas durante a espera são relidas antes
    /// de o índice voltar a "disponível").
    private func indexReturned(_ listing: ProjectListing, serial: Int?) {
        lock.withLock {
            if serial == nil || serial == indexRunningSerial { indexRunningSince = nil }
            indexListings += 1
        }
        indexBusy = false
        guard let index, !isClosed else { return }
        // Continua suspenso só se a raiz também não responde (C4).
        index.setSuspended(suspended: lock.withLock { notRespondingReported })
        let applied = index.apply(listing: listing)
        notePendingIndex()
        if applied {
            pumpIndex()
        } else {
            // Sem resultado aplicável (raiz ainda não conferida): tenta de novo depois.
            work.asyncAfter(deadline: .now() + 0.5) { [self] in pumpIndex() }
        }
    }

    /// Acompanha o início das releituras incrementais (limiar de 300 ms).
    private func notePendingIndex() {
        guard let index else { return }
        let pending = index.status().pendingFolders > 0
        lock.withLock {
            if !pending { indexPendingSince = nil } else if indexPendingSince == nil { indexPendingSince = ProcessInfo.processInfo.systemUptime }
        }
    }

    /// Estado do índice como a interface o apresenta (Q11): o do núcleo, e "construindo"
    /// quando uma releitura incremental passa de 300 ms (regra 5).
    func indexPresentation() -> (status: IndexStatusData, presented: IndexStateKind)? {
        guard let index else { return nil }
        let s = index.status()
        let since = lock.withLock { indexPendingSince }
        if s.state == .available, s.pendingFolders > 0, let since, ProcessInfo.processInfo.systemUptime - since > Self.verifyingThreshold {
            return (s, .building)
        }
        return (s, s.state)
    }

    var indexCounters: (listings: Int, peakConcurrent: Int, running: Bool) {
        lock.withLock { (indexListings, indexPeakConcurrent, indexRunningSince != nil) }
    }

    /// "Tentar de novo" do índice.
    func retryIndex() {
        work.async { [self] in
            index?.retry()
            pumpIndex()
        }
    }

    var root: ProjectRoot? { lock.withLock { rootObject } }
    var model: ProjectModel? { lock.withLock { modelObject } }
    var rootPath: Data { lock.withLock { rootPathCache } }
    var isClosed: Bool { lock.withLock { closed } }
    var isCheckPending: Bool { lock.withLock { checkPending } }
    var counters: (inFlight: Int, queued: Int, peak: Int, applied: Int, pumps: Int, checks: Int, fsevents: Int, discarded: Int, watchers: Int) {
        lock.withLock { (inFlight, queued, peak, applied, pumps, checksRun, fseventsReceived, eventsDiscarded, watcherCount) }
    }

    /// Observadores de `.gitignore` abertos (pasta ampla, ADR 0007).
    var ruleWatchersOpen: Int {
        lock.withLock { ruleWatcherCount }
    }

    // MARK: Releituras

    /// Uma rodada de releitura: imediata (pedido da interface) ou no ritmo dos avisos (a
    /// primeira depois de um período quieto também é imediata).
    func requestPump(immediate: Bool) {
        let delay: Double? = lock.withLock { () -> Double? in
            if closed || suspended { return nil }
            if immediate { return 0 }
            if pumpScheduled { return nil }
            pumpScheduled = true
            let interval = settings?.relistInterval ?? 0
            return max(0, lastPump + interval - ProcessInfo.processInfo.systemUptime)
        }
        guard let delay else { return }
        if !immediate { deliverActivity?() }
        work.asyncAfter(deadline: .now() + delay) { [self] in
            if !immediate { lock.withLock { pumpScheduled = false } }
            pumpNow()
        }
    }

    private func pumpNow() {
        let go: Bool = lock.withLock {
            guard !closed, !suspended else { return false }
            lastPump = ProcessInfo.processInfo.systemUptime
            pumps += 1
            return true
        }
        guard go, let model, let root else { return }
        work.async { [self] in pumpIndex() }
        let requests = model.takeRequests()
        if !requests.isEmpty { deliverActivity?() }
        let listingHook = listingHookForTests
        let mount = currentMount()
        for request in requests {
            let folder = request.folder
            lock.withLock {
                queued += 1
                phases[folder] = .waiting(since: ProcessInfo.processInfo.systemUptime)
            }
            // Uma vaga real (P8): a thread roda a listagem e a vaga só volta quando a
            // chamada termina. Sem vaga, o pedido espera, sem thread nem descritor.
            let ok = registry.submit(mount, kind: .operation, cost: ProjectBlockingCost.listing, owner: self, ownerCap: listingCap,
                                     dropped: { [self] in
                                         lock.withLock { queued -= 1 }
                                         received(root.unavailableListing(request: request), ran: false)
                                     }) { [self] in
                lock.withLock {
                    queued -= 1
                    inFlight += 1
                    peak = max(peak, inFlight)
                    phases[folder] = .running(since: ProcessInfo.processInfo.systemUptime)
                }
                listingHook?()
                received(root.list(request: request), ran: true)
            }
            if !ok { // a montagem acabou de ser lacrada
                lock.withLock { queued -= 1 }
                received(root.unavailableListing(request: request), ran: false)
            }
        }
    }

    /// O volume ficou indisponível: os pedidos que ainda não saíram viram "Volume
    /// indisponível" sem tocar no volume (P8, T7: nenhuma pasta fica carregando sem fim).
    private func failPendingAsUnavailable() {
        guard let model, let root, !isClosed else { return }
        for request in model.takeRequests() {
            lock.withLock { phases[request.folder] = .waiting(since: ProcessInfo.processInfo.systemUptime) }
            received(root.unavailableListing(request: request), ran: false)
        }
    }

    /// Resultados que chegam juntos são aplicados num lote só (movimentações entre
    /// pastas conhecidas precisam das duas pastas no mesmo lote, T4). Uma listagem presa
    /// não segura as outras.
    private func received(_ result: ProjectListing, ran: Bool) {
        let schedule: Bool = lock.withLock {
            if ran { inFlight -= 1 }
            phases[result.folder()] = nil
            pending.append(result)
            if applyScheduled { return false }
            applyScheduled = true
            return true
        }
        guard schedule else { return }
        work.async { [self] in
            let batch: [ProjectListing] = lock.withLock {
                applyScheduled = false
                defer { pending.removeAll() }
                return pending
            }
            guard let model, !isClosed else { return }
            let changes = ProjectPacking.changes(model.apply(listings: batch))
            lock.withLock { applied += batch.count }
            deliverChanges?(changes)
            syncFolderWatchers()
            // Renomeações e movimentações marcam pastas para reler pelo caminho novo.
            requestPump(immediate: false)
        }
    }

    // MARK: Avisos (qualquer fila)

    /// Lote do FSEvents: perdas e `MustScanSubDirs` viram sinais; `RootChanged` pede a
    /// conferência da raiz; os caminhos vão em bytes para a filtragem do núcleo (§5.2).
    func handleFSEvents(_ batch: [ProjectFSEvent]) {
        guard let model, !isClosed else { return }
        var paths: [Data] = []
        var loss = false, rootChanged = false
        var mustScan: [Data] = []
        for e in batch {
            if ProjectFSEventsWatcher.isLoss(e.flags) { loss = true }
            if ProjectFSEventsWatcher.isMustScan(e.flags) { mustScan.append(e.path); continue }
            if ProjectFSEventsWatcher.isRootChanged(e.flags) { rootChanged = true; continue }
            if ProjectFSEventsWatcher.isHousekeeping(e.flags) { continue }
            paths.append(e.path)
        }
        let rootPath = self.rootPath
        if loss || rootChanged { model.signalLoss() }
        for p in mustScan { _ = model.mustScanSubdirs(rootPath: rootPath, path: p) }
        let packed = paths.isEmpty ? Data() : ProjectPacking.pack(paths)
        let marked = paths.isEmpty ? 0 : Int((try? model.markDirtyPaths(rootPath: rootPath, packedPaths: packed)) ?? 0)
        // O mesmo lote alimenta o índice (Q6): só as pastas indexadas são marcadas.
        if let index {
            if loss || rootChanged { index.signalLoss() }
            for p in mustScan { _ = index.mustScanSubdirs(rootPath: rootPath, path: p) }
            if !paths.isEmpty, ((try? index.markDirtyPaths(rootPath: rootPath, packedPaths: packed)) ?? 0) > 0 {
                work.async { [self] in notePendingIndex() }
            }
        }
        lock.withLock {
            fseventsReceived += batch.count
            eventsDiscarded += paths.count - marked
        }
        if rootChanged { checkNow() }
        requestPump(immediate: false)
    }

    /// Aviso do kqueue numa pasta observada (pasta ampla).
    private func folderEvent(id: UInt32, parent: UInt32, _ mask: DispatchSource.FileSystemEvent) {
        guard let model, !isClosed else { return }
        _ = model.markDirty(id: id)
        if mask.contains(.delete) || mask.contains(.rename) || mask.contains(.revoke) {
            _ = model.markDirty(id: parent)
        }
        requestPump(immediate: false)
    }

    /// Aviso do descritor da raiz (A2): apagada, renomeada ou volume ejetado pedem a
    /// conferência; numa pasta ampla, mudanças no conteúdo marcam a raiz.
    private func rootEvent(_ mask: DispatchSource.FileSystemEvent) {
        guard let model, !isClosed else { return }
        if mask.contains(.revoke) {
            // Solta o descritor já: um descritor aberto atrasaria a ejeção.
            work.async { [self] in
                rootWatcher?.cancel()
                rootWatcher = nil
                stopFolderWatchers()
            }
            if let root { checks.async { root.volumeRevoked() } }
            sealMount()
        }
        if mask.contains(.delete) || mask.contains(.rename) || mask.contains(.revoke) { checkNow() }
        if mask.contains(.write) || mask.contains(.link) {
            _ = model.markDirty(id: 0)
            requestPump(immediate: false)
        }
    }

    // MARK: Conferência da raiz (C4, T6)

    /// Pede uma conferência. Devolve falso se já houver uma pendente (no máximo uma).
    @discardableResult
    func checkNow() -> Bool {
        let start: Bool = lock.withLock {
            if closed || checkPending { return false }
            checkPending = true
            checkStarted = nil // aguardando vaga: ainda não começou
            checkRequested = ProcessInfo.processInfo.systemUptime
            checksRun += 1
            return true
        }
        guard start, let root else {
            if start { lock.withLock { checkPending = false } }
            return false
        }
        let number = counters.checks
        // Limiares de 300 ms (na batida, nunca na fila de trabalho): esperando vaga desde o
        // pedido é "Aguardando para verificar"; em execução, "Verificando…" conta do início da
        // EXECUÇÃO (depois de uma espera, o pedido é antigo).
        timers.asyncAfter(deadline: .now() + Self.verifyingThreshold) { [self] in
            let waiting = lock.withLock { !closed && checkPending && checksRun == number && checkStarted == nil }
            if waiting { deliverCheckWaiting?() }
        }
        let hook = checkHookForTests
        let ok = registry.submit(currentMount(), kind: .check, cost: ProjectBlockingCost.check, owner: self,
                                 dropped: { [self] in lock.withLock { checkPending = false; checkStarted = nil } }) { [self] in
            lock.withLock { checkStarted = ProcessInfo.processInfo.systemUptime } // o tempo limite conta daqui
            timers.asyncAfter(deadline: .now() + Self.verifyingThreshold) { [self] in
                let slow = lock.withLock { !closed && checkPending && checksRun == number && checkStarted != nil }
                if slow { deliverCheckSlow?() }
            }
            hook?()
            let status = root.check()
            work.async { [self] in handleCheck(ProjectPacking.rootState(status), path: root.path(), watch: root.watchDescriptor()) }
        }
        if !ok { lock.withLock { checkPending = false } }
        return ok
    }

    /// Batida periódica: conferência nova, ou "não responde" se a pendente passou do
    /// tempo limite (sem começar outra).
    private func tick() {
        guard let settings else { return }
        let report: Bool = lock.withLock {
            // Só uma conferência EM EXECUÇÃO passa do tempo limite: aguardar vaga não é
            // sinal de volume sem resposta (P8).
            guard !closed, checkPending, let started = checkStarted else { return false }
            if !notRespondingReported && ProcessInfo.processInfo.systemUptime - started > settings.rootCheckTimeout {
                notRespondingReported = true
                suspended = true
                return true
            }
            return false
        }
        if report {
            // Mesmo efeito de segurança da desconexão, sem atribuir causa: a árvore fica
            // "verificando" e nada novo é listado até a raiz responder.
            model?.signalLoss()
            index?.signalLoss()
            index?.setSuspended(suspended: true)
            deliverRoot?(.notResponding)
            return
        }
        if !isCheckPending { checkNow() }
    }

    private func handleCheck(_ state: ProjectRootState, path: Data, watch: RootWatchDescriptor?) {
        let wasSuspended: Bool = lock.withLock {
            checkPending = false
            checkStarted = nil
            notRespondingReported = false
            rootPathCache = path
            return suspended
        }
        guard !isClosed else { return }
        switch state {
        case .found(_, let moved):
            lock.withLock { suspended = false }
            if let index {
                index.setRootUnavailable(unavailable: false)
                if wasSuspended { index.setSuspended(suspended: lock.withLock { indexRunningSince != nil }) }
            }
            syncRootWatcher(watch)
            if moved || wasSuspended { restartStream() }
            if wasSuspended {
                syncFolderWatchers()
                model?.signalLoss() // o que mudou enquanto não respondia ou estava fora
                index?.signalLoss()
                requestPump(immediate: true)
            }
        case .volumeGone, .notFound, .replaced:
            // Sem novas listagens e sem descritores presos ao volume.
            lock.withLock { suspended = true }
            index?.setRootUnavailable(unavailable: true)
            stopObservation(keepTimer: true)
            syncRootWatcher(watch)
            if case .volumeGone = state {
                // A montagem acabou: a entrada é lacrada e o que esperava vaga ou ainda
                // não saiu vira "Volume indisponível" (nenhuma pasta carregando sem fim).
                sealMount()
                failPendingAsUnavailable()
            }
        case .unverifiable, .notResponding:
            break
        }
        deliverRoot?(state)
    }

    // MARK: Adaptadores (fila de trabalho)

    func startObservation() {
        work.async { [self] in
            guard let settings, !isClosed else { return }
            syncRootWatcher(root?.watchDescriptor())
            restartStream()
            syncFolderWatchers()
            let t = DispatchSource.makeTimerSource(queue: timers)
            t.schedule(deadline: .now() + settings.rootCheckInterval, repeating: settings.rootCheckInterval / 2)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    private var isBroadProject: Bool { lock.withLock { broad } }

    /// Fluxo FSEvents na raiz atual (projetos comuns): refeito quando a raiz muda de
    /// caminho, porque o fluxo segue o caminho em que foi criado.
    /// A criação do fluxo (com `WatchRoot`) abre as pastas do caminho e pode ficar presa:
    /// roda numa vaga, com a reserva de profundidade + 4 descritores. Depois de criado, o
    /// fluxo mantém esses descritores: eles passam para a conta permanente (P8).
    private func restartStream() {
        stopStream()
        guard let settings, !isBroadProject, !isClosed else { return }
        streamGeneration += 1
        let generation = streamGeneration
        let path = rootPath
        let cost = ProjectBlockingCost.fsevents(path: path)
        let mount = currentMount()
        registry.submit(mount, kind: .operation, cost: cost, owner: self, ownerCap: listingCap) { [weak self] in
            guard let self else { return }
            let watcher = ProjectFSEventsWatcher(path: path, latency: settings.fseventsLatency, queue: events) { [weak self] batch in
                self?.handleFSEvents(batch)
            }
            work.async { [self] in
                guard let watcher else { return }
                if generation == streamGeneration && !isClosed && fsevents == nil {
                    fsevents = watcher
                    fseventsCost = cost
                    fseventsMount = mount
                    registry.addPersistentFSEvents(mount, cost)
                } else {
                    watcher.stop() // pedido antigo (raiz mudou, projeto encerrado)
                }
            }
        }
    }

    private func stopStream() {
        fsevents?.stop()
        fsevents = nil
        if let m = fseventsMount { registry.removePersistentFSEvents(m, fseventsCost) }
        fseventsMount = nil
        fseventsCost = 0
    }

    /// Observador da raiz no descritor emprestado do A2 (refeito quando a geração muda).
    private func syncRootWatcher(_ watch: RootWatchDescriptor?) {
        guard settings != nil else { return }
        guard let watch else {
            rootWatcher?.cancel()
            rootWatcher = nil
            rootWatchGeneration = 0
            return
        }
        if rootWatcher != nil && watch.generation == rootWatchGeneration { return }
        rootWatcher?.cancel()
        var mask: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        if isBroadProject { mask.formUnion([.write, .link]) }
        rootWatcher = ProjectFolderWatcher(fd: watch.fd, owned: false, folder: 0, parent: nil, mask: mask, queue: events) { [weak self] m in
            self?.rootEvent(m)
        }
        rootWatchGeneration = watch.generation
    }

    /// Descritores kqueue = pastas observadas pelo orçamento do núcleo (pasta ampla).
    private func syncFolderWatchers() {
        guard settings != nil, isBroadProject, !isClosed, let model else { return }
        let suspendedNow = lock.withLock { suspended }
        let wanted = Set(model.observedFolders().filter { $0 != 0 })
        for (id, w) in folderWatchers where !wanted.contains(id) || suspendedNow {
            w.cancel()
            folderWatchers[id] = nil
        }
        if !suspendedNow {
            let base = rootPath
            for id in wanted where folderWatchers[id] == nil {
                guard let packed = model.components(id: id), let fileID = model.folderFileId(id: id) else { continue }
                let names = ProjectPacking.names(packed)
                var path = base
                for n in names { path.append(UInt8(ascii: "/")); path.append(n) }
                var parent: UInt32 = 0
                for n in names.dropLast() { parent = model.child(parent: parent, name: n) ?? parent }
                if openingWatchers.contains(id) { continue }
                openingWatchers.insert(id)
                // Abrir o descritor pode ficar preso no sistema (P7): roda numa vaga, fora
                // da fila de trabalho, que nunca espera por ele.
                let folderPath = path
                let parentID = parent
                registry.submit(currentMount(), kind: .operation, cost: ProjectBlockingCost.folderWatch, owner: self, ownerCap: listingCap,
                                dropped: { [self] in work.async { [self] in openingWatchers.remove(id) } }) { [self] in
                    let opened = projectOpenFolder(path: folderPath, expectedFileID: fileID)
                    work.async { [self] in installWatcher(id: id, parent: parentID, opened) }
                }
            }
        }
        lock.withLock { watcherCount = folderWatchers.count }
        syncRuleWatchers(model: model, suspended: suspendedNow)
    }

    /// Observadores dos `.gitignore` = os que o núcleo contou no orçamento (ADR 0007, E2).
    /// Abrir pode ficar preso no sistema, como abrir uma pasta (P7): roda numa vaga, com o
    /// mesmo custo.
    private func syncRuleWatchers(model: ProjectModel, suspended suspendedNow: Bool) {
        let wanted = Dictionary(model.observedRuleFiles().map { ($0.folder, $0.fileId) }, uniquingKeysWith: { a, _ in a })
        for (id, w) in ruleWatchers where wanted[id] != w.fileID || suspendedNow {
            w.watcher.cancel()
            ruleWatchers[id] = nil
        }
        if !suspendedNow {
            for (id, fileID) in wanted where ruleWatchers[id] == nil && !openingRuleWatchers.contains(id) {
                guard let packed = model.components(id: id) else { continue }
                var path = rootPath
                for n in ProjectPacking.names(packed) { path.append(UInt8(ascii: "/")); path.append(n) }
                path.append(contentsOf: Array("/.gitignore".utf8))
                openingRuleWatchers.insert(id)
                let filePath = path
                registry.submit(currentMount(), kind: .operation, cost: ProjectBlockingCost.folderWatch, owner: self, ownerCap: listingCap,
                                dropped: { [self] in work.async { [self] in openingRuleWatchers.remove(id) } }) { [self] in
                    let opened = projectOpenRuleFile(path: filePath, expectedFileID: fileID)
                    work.async { [self] in installRuleWatcher(id: id, fileID: fileID, opened) }
                }
            }
        }
        lock.withLock { ruleWatcherCount = ruleWatchers.count }
    }

    /// Resultado da abertura do observador do `.gitignore` (fila de trabalho).
    private func installRuleWatcher(id: UInt32, fileID: UInt64, _ opened: ProjectFolderOpen) {
        openingRuleWatchers.remove(id)
        let stillWanted = !isClosed && !lock.withLock({ suspended }) && ruleWatchers[id] == nil
            && (model?.observedRuleFiles().contains { $0.folder == id && $0.fileId == fileID } ?? false)
        switch opened {
        case .watcher(let fd):
            guard stillWanted else { Darwin.close(fd); return }
            let w = ProjectFolderWatcher(fd: fd, owned: true, folder: id, parent: nil, mask: [.write, .extend, .attrib, .delete, .rename, .revoke, .link], queue: events) { [weak self] _ in
                self?.ruleFileEvent(id: id)
            }
            ruleWatchers[id] = (fileID, w)
        case .noDescriptor:
            // Sem descritor: a pasta inteira fica "não observada" (possivelmente
            // desatualizada) e o observador dela também sai.
            if stillWanted, model?.ruleWatchFailed(id: id) == true { syncFolderWatchers() }
        case .moved:
            // O arquivo mudou (substituído ou apagado): a pasta é relida e o núcleo decide.
            if stillWanted { ruleFileEvent(id: id) }
        }
        lock.withLock { ruleWatcherCount = ruleWatchers.count }
    }

    /// Aviso do `.gitignore` de uma pasta ampla: relê a pasta (o `.gitignore` é lido junto).
    private func ruleFileEvent(id: UInt32) {
        guard let model, !isClosed else { return }
        _ = model.markDirty(id: id)
        requestPump(immediate: false)
    }

    /// Resultado da abertura do descritor kqueue (fila de trabalho).
    private func installWatcher(id: UInt32, parent: UInt32, _ opened: ProjectFolderOpen) {
        openingWatchers.remove(id)
        let stillWanted = !isClosed && !lock.withLock({ suspended }) && folderWatchers[id] == nil
            && (model?.observedFolders().contains(id) ?? false)
        switch opened {
        case .watcher(let fd):
            guard stillWanted else { Darwin.close(fd); return }
            folderWatchers[id] = ProjectFolderWatcher(fd: fd, owned: true, folder: id, parent: parent, mask: [.write, .delete, .rename, .revoke, .link], queue: events) { [weak self] m in
                self?.folderEvent(id: id, parent: parent, m)
            }
        case .noDescriptor:
            if stillWanted { _ = model?.observationFailed(id: id) }
        case .moved:
            guard stillWanted, let model else { break }
            _ = model.markDirty(id: parent)
            _ = model.markDirty(id: id)
            requestPump(immediate: false)
        }
        lock.withLock { watcherCount = folderWatchers.count }
    }

    private func stopFolderWatchers() {
        for w in folderWatchers.values { w.cancel() }
        folderWatchers.removeAll()
        for w in ruleWatchers.values { w.watcher.cancel() }
        ruleWatchers.removeAll()
        lock.withLock {
            watcherCount = 0
            ruleWatcherCount = 0
        }
    }

    private func stopObservation(keepTimer: Bool) {
        stopStream()
        streamGeneration += 1 // uma criação em andamento é descartada ao terminar
        stopFolderWatchers()
        if !keepTimer {
            rootWatcher?.cancel()
            rootWatcher = nil
            timer?.cancel()
            timer = nil
        }
    }

    /// O modelo mudou por um pedido da interface (expandir, recolher, Atualizar): os
    /// observadores kqueue acompanham as pastas observadas.
    func syncObservers() {
        work.async { [self] in syncFolderWatchers() }
    }

    /// Encerramento (T5): parar a observação → marcar encerrado → cancelar → liberar. Os
    /// descritores da raiz são soltos com os objetos da fronteira (as listagens em
    /// andamento ainda os seguram até terminar).
    func close() {
        work.async { [self] in stopObservation(keepTimer: false) }
        lock.withLock { closed = true }
        // As que esperam vaga saem da espera; as em execução terminam (não dá para
        // interrompê-las), são descartadas e só então devolvem a vaga.
        registry.cancelWaiting(owner: self)
        registry.cancelWaiting(owner: indexOwner)
        work.async { [self] in
            model?.close()
            index?.close()
            let mount: ProjectMount? = lock.withLock {
                rootObject = nil
                modelObject = nil
                indexObject = nil
                defer { mountRef = nil }
                return mountRef
            }
            if let mount { registry.release(mount) }
        }
    }
}

// MARK: - Sessão (thread principal)

/// Um projeto aberto: a ponte entre o núcleo e a interface (ainda sem explorador visual).
@MainActor
final class ProjectSession {
    private let engine: ProjectEngine
    private let budget: ProjectDescriptorBudget
    private(set) var isOpen = false
    private(set) var isClosed = false
    private(set) var rootState: ProjectRootState?
    private(set) var broadKind: ProjectBroadKind?
    /// Lotes de mudanças entregues (testes).
    private(set) var deliveredBatches = 0

    /// Abertura concluída (na thread principal).
    var onOpened: ((Result<ProjectBroadKind?, ProjectOpenError>) -> Void)?
    /// Mudanças de um lote aplicado (na thread principal).
    var onChange: ((ProjectChangeSet) -> Void)?
    /// Resultado de uma conferência da raiz (na thread principal).
    var onRootState: ((ProjectRootState) -> Void)?
    /// A conferência da raiz espera vaga há mais de 300 ms (P8: "Aguardando para
    /// verificar este volume"; não é C4). O próximo `onRootState` encerra esse estado.
    var onRootCheckWaiting: (() -> Void)?
    /// Uma conferência da raiz passou de 300 ms sem terminar (na thread principal; P5:
    /// "Verificando…", C4). O próximo `onRootState` encerra esse estado.
    var onRootCheckSlow: (() -> Void)?
    /// Há releituras a caminho (na thread principal; P5: limiar do "verificando").
    var onActivity: (() -> Void)?

    /// Cria a sessão e abre a raiz em segundo plano. `rootPath` é o caminho canônico em
    /// bytes; `home` é a pasta do usuário (para reconhecer raízes amplas). O limite de
    /// listagens simultâneas e os parâmetros de observação são de quem cria (sem
    /// observação, os avisos só chegam pelos métodos de marcação).
    init(rootPath: Data, home: Data, budget: ProjectDescriptorBudget, maxConcurrentListings: Int, observation: ProjectObservationSettings? = nil,
         indexLimit: UInt64? = nil) {
        self.engine = ProjectEngine(maxConcurrentListings: maxConcurrentListings, settings: observation)
        engine.indexLimitForTests = indexLimit
        self.budget = budget
        let engine = self.engine, core = budget.core
        engine.deliverChanges = { [weak self] changes in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.delivered(changes) } }
        }
        engine.deliverRoot = { [weak self] state in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.rootChecked(state) } }
        }
        engine.deliverCheckSlow = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, !self.isClosed { self.onRootCheckSlow?() } } }
        }
        engine.deliverCheckWaiting = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, !self.isClosed { self.onRootCheckWaiting?() } } }
        }
        engine.deliverActivity = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, !self.isClosed { self.onActivity?() } } }
        }
        // Abrir e conferir a raiz pode ficar preso no sistema: roda na vaga de conferência
        // da montagem (P8), nunca numa fila que outras operações esperam.
        let opening: @Sendable () -> Void = { [weak self] in
            let outcome: Result<ProjectBroadKind?, ProjectOpenError>
            var state: ProjectRootState?
            do {
                let root = try ProjectRoot.open(path: rootPath)
                let status = ProjectPacking.rootState(root.check())
                state = status
                if case .found = status {
                    let kind = root.broadKind(home: home).map(Self.broad)
                    engine.attach(root: root, model: ProjectModel(broad: kind != nil, budget: core), broad: kind != nil)
                    outcome = .success(kind)
                } else {
                    outcome = .failure(.notVerified(status))
                }
            } catch let e as RootOpenFailure {
                outcome = .failure(Self.openError(e))
            } catch {
                outcome = .failure(.other(0))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.opened(outcome, state: state) }
            }
        }
        let mount = engine.currentMount(path: rootPath)
        let submitted = engine.registry.submit(mount, kind: .check, cost: ProjectBlockingCost.check, owner: engine,
                                               dropped: { [weak self] in
                                                   DispatchQueue.main.async { MainActor.assumeIsolated { self?.opened(.failure(.notVerified(.volumeGone)), state: .volumeGone) } }
                                               }, run: opening)
        if !submitted { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.opened(.failure(.notVerified(.volumeGone)), state: .volumeGone) } } }
    }

    private nonisolated static func broad(_ k: BroadKind) -> ProjectBroadKind {
        switch k {
        case .systemRoot: .systemRoot
        case .home: .home
        case .volumeRoot: .volumeRoot
        case .container: .container
        }
    }

    private nonisolated static func openError(_ e: RootOpenFailure) -> ProjectOpenError {
        switch e {
        case .NotADirectory: .notADirectory
        case .NotFound: .notFound
        case .PermissionDenied: .permissionDenied
        case .Other(let code): .other(code)
        }
    }

    private func opened(_ outcome: Result<ProjectBroadKind?, ProjectOpenError>, state: ProjectRootState?) {
        guard !isClosed else { return }
        rootState = state
        if case .success(let kind) = outcome {
            isOpen = true
            broadKind = kind
            engine.requestPump(immediate: true)
            engine.startObservation()
        }
        onOpened?(outcome)
    }

    private func delivered(_ changes: ProjectChangeSet) {
        guard !isClosed else { return } // projeto encerrado: nada chega à interface
        deliveredBatches += 1
        onChange?(changes)
    }

    private func rootChecked(_ state: ProjectRootState) {
        guard !isClosed else { return }
        rootState = state
        onRootState?(state)
    }

    private func model() throws(ProjectSessionError) -> ProjectModel {
        if isClosed { throw .closed }
        guard isOpen, let m = engine.model else { throw .notOpen }
        return m
    }

    // MARK: Pedidos da interface

    var isBroad: Bool { broadKind != nil }

    func expand(_ parent: ProjectFolderID, name: Data) throws(ProjectSessionError) -> ProjectFolderID {
        let m = try model()
        do {
            let id = ProjectFolderID(raw: try m.expand(parent: parent.raw, name: name))
            engine.requestPump(immediate: true)
            engine.syncObservers()
            return id
        } catch { throw ProjectPacking.sessionError(error) }
    }

    /// Recolhe. Devolve as pastas que saíram do modelo (pasta ampla); os observadores
    /// delas são fechados na próxima sincronização dos adaptadores.
    @discardableResult
    func collapse(_ folder: ProjectFolderID) throws(ProjectSessionError) -> [ProjectFolderID] {
        let m = try model()
        do {
            let gone = try m.collapse(id: folder.raw).map(ProjectFolderID.init(raw:))
            engine.syncObservers()
            return gone
        } catch { throw ProjectPacking.sessionError(error) }
    }

    /// "Atualizar".
    func refresh(_ folder: ProjectFolderID) throws(ProjectSessionError) {
        let m = try model()
        do { try m.refresh(id: folder.raw) } catch { throw ProjectPacking.sessionError(error) }
        engine.requestPump(immediate: true)
    }

    func entries(_ folder: ProjectFolderID) -> [ProjectEntry]? {
        guard let m = try? model(), let fe = m.classifiedEntries(id: folder.raw) else { return nil }
        return ProjectPacking.classifiedEntries(fe)
    }

    func state(_ folder: ProjectFolderID) -> ProjectFolderState? {
        guard let m = try? model() else { return nil }
        return Self.convert(m.status(id: folder.raw))
    }

    /// Estado de uma pasta, de qualquer fila (P5: a interface não espera a trava do modelo
    /// na thread principal enquanto a fila de trabalho aplica listagens grandes, RB3).
    nonisolated func stateOffMain(_ folder: ProjectFolderID) -> ProjectFolderState? {
        guard !engine.isClosed, let m = engine.model else { return nil }
        return Self.convert(m.status(id: folder.raw))
    }

    /// A árvore inteira espera releitura (depois de uma perda), de qualquer fila.
    nonisolated var isVerifyingAllOffMain: Bool {
        guard !engine.isClosed, let m = engine.model else { return false }
        return m.isVerifyingAll()
    }

    private nonisolated static func convert(_ s: FolderStatus) -> ProjectFolderState {
        ProjectFolderState(known: s.known, listed: s.listed, expanded: s.expanded, verifying: s.verifying,
                                  error: s.error.map(ProjectPacking.listError),
                                  observation: s.observation.map { o in
                                      switch o {
                                      case .byStream: .byStream
                                      case .observed: .observed
                                      case .notObserved: .notObserved
                                      }
                                  },
                                  entryCount: Int(s.entryCount))
    }

    /// Entradas de uma pasta, de qualquer fila (P5: a ordem do Finder é calculada fora da
    /// thread principal, T2). `nil` se a pasta não está listada ou o projeto encerrou.
    nonisolated func entriesOffMain(_ folder: ProjectFolderID) -> [ProjectEntry]? {
        guard !engine.isClosed, let m = engine.model, let fe = m.classifiedEntries(id: folder.raw) else { return nil }
        return ProjectPacking.classifiedEntries(fe)
    }

    /// Fase da listagem pendente de uma pasta, de qualquer fila (P8): aguardando vaga ou em
    /// execução desde quando. nil: nenhuma pendente.
    nonisolated func phaseOffMain(_ folder: ProjectFolderID) -> ProjectBlockingPhase? { engine.phase(folder.raw) }

    /// Resumo das operações pendentes, de qualquer fila (P8): listagens em execução há mais
    /// de `slowAfter`, listagens aguardando vaga e se a conferência espera vaga.
    nonisolated func blockingSummaryOffMain(slowAfter: Double) -> ProjectBlockingSummary {
        engine.blockingSummary(slowAfter: slowAfter)
    }

    /// Último caminho conferido da raiz, em bytes (rótulo e base para abrir arquivos; não
    /// prova identidade).
    var rootPath: Data { engine.rootPath }

    /// Caminho de uma pasta conhecida, relativo à raiz (componentes em bytes).
    func components(_ folder: ProjectFolderID) -> [Data]? {
        guard let m = try? model(), let packed = m.components(id: folder.raw) else { return nil }
        return ProjectPacking.names(packed)
    }

    func child(_ parent: ProjectFolderID, name: Data) -> ProjectFolderID? {
        (try? model())?.child(parent: parent.raw, name: name).map(ProjectFolderID.init(raw:))
    }

    var isVerifyingAll: Bool { (try? model())?.isVerifyingAll() ?? false }

    // MARK: Avisos (os adaptadores da P4 usam o motor diretamente, fora da thread principal)

    func markDirty(_ folder: ProjectFolderID) {
        guard let m = try? model(), m.markDirty(id: folder.raw) else { return }
        engine.requestPump(immediate: false)
    }

    /// Lote de caminhos de evento. Devolve quantos marcaram alguma pasta.
    @discardableResult
    func markDirty(paths: [Data]) -> Int {
        guard let m = try? model() else { return 0 }
        let n = (try? m.markDirtyPaths(rootPath: engine.rootPath, packedPaths: ProjectPacking.pack(paths))) ?? 0
        if n > 0 { engine.requestPump(immediate: false) }
        return Int(n)
    }

    func mustScanSubdirs(_ path: Data) {
        guard let m = try? model(), m.mustScanSubdirs(rootPath: engine.rootPath, path: path) else { return }
        engine.requestPump(immediate: false)
    }

    /// Perda de eventos ou `RootChanged`.
    func signalLoss() {
        guard let m = try? model() else { return }
        m.signalLoss()
        engine.requestPump(immediate: false)
    }

    /// Conferência da raiz, fora da thread principal. No máximo uma pendente: devolve
    /// falso se já houver uma (a interface não oferece "Tentar de novo" enquanto isso, C4).
    @discardableResult
    func checkRoot() -> Bool {
        guard isOpen, !isClosed else { return false }
        return engine.checkNow()
    }

    /// Há uma conferência da raiz em andamento.
    var isRootCheckPending: Bool { engine.isCheckPending }

    /// Encerra (T5): para a observação, o núcleo devolve os observadores ao orçamento e
    /// descarta os resultados que chegarem depois; nada mais é entregue à interface.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        isOpen = false
        engine.close()
    }

    // MARK: Instrumentação (testes)

    var listingsInFlight: Int { engine.counters.inFlight }
    /// Listagens na fila, ainda sem começar (testes).
    var listingsQueued: Int { engine.counters.queued }
    var peakConcurrentListings: Int { engine.counters.peak }
    var appliedResults: Int { engine.counters.applied }
    var relistRounds: Int { engine.counters.pumps }
    var rootChecksStarted: Int { engine.counters.checks }
    var fseventsReceived: Int { engine.counters.fsevents }
    var eventsDiscarded: Int { engine.counters.discarded }
    var kqueueWatchers: Int { engine.counters.watchers }
    /// Observadores de `.gitignore` abertos numa pasta ampla (ADR 0007, E2).
    var ruleWatchers: Int { engine.ruleWatchersOpen }
    /// Entrega eventos sintéticos ao mesmo tratamento do FSEvents (testes: perdas,
    /// duplicados, fora de ordem, marcadores).
    nonisolated func injectFSEventsForTests(_ batch: [ProjectFSEvent]) { engine.events.async { [engine] in engine.handleFSEvents(batch) } }
    /// Gancho que roda antes de cada conferência da raiz (testes: volume sem resposta).
    nonisolated func setRootCheckHookForTests(_ hook: (@Sendable () -> Void)?) { engine.checkHookForTests = hook }
    /// Gancho que roda antes de cada listagem (testes: listagem demorada).
    nonisolated func setListingHookForTests(_ hook: (@Sendable () -> Void)?) { engine.listingHookForTests = hook }
    // MARK: Índice (ADR 0007, E3)

    /// Situação do índice e o estado como a interface o apresenta (Q11). De qualquer fila.
    nonisolated func indexStatusOffMain() -> (status: IndexStatusData, presented: IndexStateKind)? { engine.indexPresentation() }
    /// "Tentar de novo" do índice.
    func retryIndex() { engine.retryIndex() }
    /// Começa uma consulta da abertura rápida (ADR 0007, Q8): a anterior, se ainda estiver
    /// rodando, é abandonada. Não espera nada. nil: sem índice.
    nonisolated func beginIndexQuery() -> UInt64? { engine.index?.beginQuery() }
    /// Consulta por nome (fora da thread principal): a consulta vai em NFC e em NFD; o núcleo
    /// casa com qualquer das duas. Caminhos relativos à raiz, em bytes.
    nonisolated func queryIndexOffMain(ticket: UInt64, text: String) -> (total: Int, paths: [Data], cancelled: Bool)? {
        guard let index = engine.index else { return nil }
        let forms = [Data(text.precomposedStringWithCanonicalMapping.utf8), Data(text.decomposedStringWithCanonicalMapping.utf8)]
        let r = index.query(ticket: ticket, forms: forms, limit: UInt32(ProjectQuickOpenLimits.maxResults))
        return (Int(r.total), ProjectPacking.names(r.paths), r.cancelled)
    }
    /// Caminhos mantidos pelo índice (testes; a consulta é da E4).
    nonisolated func indexPathsForTests() -> [Data] { engine.index.map { ProjectPacking.names($0.entryPaths()) } ?? [] }
    var indexListings: Int { engine.indexCounters.listings }
    var indexPeakConcurrent: Int { engine.indexCounters.peakConcurrent }
    var indexRunning: Bool { engine.indexCounters.running }
    /// Montagem atual da raiz (testes).
    nonisolated func mountForTests() -> ProjectMount { engine.currentMount() }
    /// Gancho que roda antes de cada listagem do índice (testes).
    nonisolated func setIndexListingHookForTests(_ hook: (@Sendable () -> Void)?) { engine.indexListingHookForTests = hook }

    /// Espera a fila de trabalho esvaziar (testes): não usar na interface.
    nonisolated func drainWorkQueueForTests() { engine.work.sync {} }
}

/// Dono das vagas de índice no registro (ADR 0007, E3): separado do motor, para o limite
/// de uma operação de índice por projeto e para retirar só os pedidos do índice.
final class ProjectIndexOwner: @unchecked Sendable {}
