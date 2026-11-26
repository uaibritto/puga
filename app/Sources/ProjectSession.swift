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
    /// Texto exibido, derivado dos bytes (nunca usado para procurar um item).
    var displayName: String { String(decoding: name, as: UTF8.self) }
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
    let errors: [ProjectFolderID: ProjectListError]
    let discarded: Int
}

enum ProjectRootState: Equatable, Sendable {
    case found(path: Data, moved: Bool)
    case replaced(path: Data)
    case notFound(path: Data)
    case volumeGone
    case unverifiable(path: Data, code: Int32)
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
            errors: Dictionary(c.errors.map { (ProjectFolderID(raw: $0.folder), listError($0.error)) }, uniquingKeysWith: { _, b in b }),
            discarded: Int(c.discarded))
    }
}

// MARK: - Motor (fora da thread principal)

/// Filas e objetos da fronteira. Os objetos gerados são seguros entre threads pelas
/// travas do Rust (ADR 0002); aqui só há uma trava para os resultados pendentes e os
/// contadores.
private final class ProjectEngine: @unchecked Sendable {
    let work = DispatchQueue(label: "dev.orka.projeto", qos: .userInitiated)
    let listings = OperationQueue()
    private let lock = NSLock()
    private var pending: [ProjectListing] = []
    private var applyScheduled = false
    private var closed = false
    private var rootObject: ProjectRoot?
    private var modelObject: ProjectModel?
    var root: ProjectRoot? { lock.withLock { rootObject } }
    var model: ProjectModel? { lock.withLock { modelObject } }
    // Instrumentação (testes): listagens em execução (não as que esperam na fila).
    private var inFlight = 0
    private var queued = 0
    private var peak = 0
    private var applied = 0

    init(maxConcurrentListings: Int) {
        listings.maxConcurrentOperationCount = max(1, maxConcurrentListings)
        listings.qualityOfService = .userInitiated
        listings.name = "dev.orka.projeto.listagens"
    }

    func attach(root: ProjectRoot, model: ProjectModel) {
        lock.withLock {
            rootObject = root
            modelObject = model
        }
    }

    var isClosed: Bool { lock.withLock { closed } }
    var counters: (inFlight: Int, queued: Int, peak: Int, applied: Int) { lock.withLock { (inFlight, queued, peak, applied) } }

    /// Pedidos pendentes do modelo viram listagens na fila de listagens.
    func pump(deliver: @escaping @Sendable (ProjectChangeSet) -> Void) {
        work.async { [self] in
            guard !isClosed, let model, let root else { return }
            for request in model.takeRequests() {
                lock.withLock { queued += 1 }
                listings.addOperation { [self] in
                    lock.withLock {
                        queued -= 1
                        inFlight += 1
                        peak = max(peak, inFlight)
                    }
                    let result = root.list(request: request)
                    received(result, deliver: deliver)
                }
            }
        }
    }

    /// Resultados que chegam juntos são aplicados num lote só (movimentações entre
    /// pastas conhecidas precisam das duas pastas no mesmo lote, T4). Uma listagem presa
    /// não segura as outras.
    private func received(_ result: ProjectListing, deliver: @escaping @Sendable (ProjectChangeSet) -> Void) {
        let schedule: Bool = lock.withLock {
            inFlight -= 1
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
            deliver(changes)
            // Renomeações e movimentações marcam pastas para reler pelo caminho novo.
            pump(deliver: deliver)
        }
    }

    func close() {
        lock.withLock { closed = true }
        listings.cancelAllOperations() // as que ainda não começaram; as em andamento terminam e são descartadas
        work.async { [self] in model?.close() }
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

    /// Cria a sessão e abre a raiz em segundo plano. `rootPath` é o caminho canônico em
    /// bytes; `home` é a pasta do usuário (para reconhecer raízes amplas). O limite de
    /// listagens simultâneas é de quem cria (estimativas de C3, não regra de produto).
    init(rootPath: Data, home: Data, budget: ProjectDescriptorBudget, maxConcurrentListings: Int) {
        self.engine = ProjectEngine(maxConcurrentListings: maxConcurrentListings)
        self.budget = budget
        let engine = self.engine, core = budget.core
        engine.work.async { [weak self] in
            let outcome: Result<ProjectBroadKind?, ProjectOpenError>
            var state: ProjectRootState?
            do {
                let root = try ProjectRoot.open(path: rootPath)
                let status = ProjectPacking.rootState(root.check())
                state = status
                if case .found = status {
                    let kind = root.broadKind(home: home).map(Self.broad)
                    engine.attach(root: root, model: ProjectModel(broad: kind != nil, budget: core))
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
            pump()
        }
        onOpened?(outcome)
    }

    private func pump() {
        engine.pump { [weak self] changes in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.delivered(changes) }
            }
        }
    }

    private func delivered(_ changes: ProjectChangeSet) {
        guard !isClosed else { return } // projeto encerrado: nada chega à interface
        deliveredBatches += 1
        onChange?(changes)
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
            pump()
            return id
        } catch { throw ProjectPacking.sessionError(error) }
    }

    /// Recolhe. Devolve as pastas que saíram do modelo (pasta ampla).
    @discardableResult
    func collapse(_ folder: ProjectFolderID) throws(ProjectSessionError) -> [ProjectFolderID] {
        let m = try model()
        do { return try m.collapse(id: folder.raw).map(ProjectFolderID.init(raw:)) } catch { throw ProjectPacking.sessionError(error) }
    }

    /// "Atualizar".
    func refresh(_ folder: ProjectFolderID) throws(ProjectSessionError) {
        let m = try model()
        do { try m.refresh(id: folder.raw) } catch { throw ProjectPacking.sessionError(error) }
        pump()
    }

    func entries(_ folder: ProjectFolderID) -> [ProjectEntry]? {
        guard let m = try? model(), let packed = m.entries(id: folder.raw) else { return nil }
        return ProjectPacking.entries(packed)
    }

    func state(_ folder: ProjectFolderID) -> ProjectFolderState? {
        guard let m = try? model() else { return nil }
        let s = m.status(id: folder.raw)
        return ProjectFolderState(known: s.known, listed: s.listed, expanded: s.expanded, verifying: s.verifying,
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

    func child(_ parent: ProjectFolderID, name: Data) -> ProjectFolderID? {
        (try? model())?.child(parent: parent.raw, name: name).map(ProjectFolderID.init(raw:))
    }

    var isVerifyingAll: Bool { (try? model())?.isVerifyingAll() ?? false }

    // MARK: Avisos dos adaptadores (P4)

    func markDirty(_ folder: ProjectFolderID) {
        guard let m = try? model(), m.markDirty(id: folder.raw) else { return }
        pump()
    }

    /// Lote de caminhos de evento (FSEvents). Devolve quantos marcaram alguma pasta.
    @discardableResult
    func markDirty(paths: [Data]) -> Int {
        guard let m = try? model(), let root = engine.root else { return 0 }
        let n = (try? m.markDirtyPaths(rootPath: root.path(), packedPaths: ProjectPacking.pack(paths))) ?? 0
        if n > 0 { pump() }
        return Int(n)
    }

    func mustScanSubdirs(_ path: Data) {
        guard let m = try? model(), let root = engine.root, m.mustScanSubdirs(rootPath: root.path(), path: path) else { return }
        pump()
    }

    /// Perda de eventos ou `RootChanged`.
    func signalLoss() {
        guard let m = try? model() else { return }
        m.signalLoss()
        pump()
    }

    /// Conferência da raiz, fora da thread principal (na abertura, a cada aviso e
    /// periodicamente; o agendamento periódico é da P4).
    func checkRoot() {
        guard isOpen, !isClosed, let root = engine.root else { return }
        engine.work.async { [weak self] in
            let state = ProjectPacking.rootState(root.check())
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.isClosed else { return }
                    self.rootState = state
                    self.onRootState?(state)
                }
            }
        }
    }

    /// Encerra (T5): o núcleo devolve os observadores ao orçamento e descarta os
    /// resultados que chegarem depois; nada mais é entregue à interface.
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
    /// Espera a fila de trabalho esvaziar (testes): não usar na interface.
    nonisolated func drainWorkQueueForTests() { engine.work.sync {} }
}
