// Bloco 8, P5: modelo visual da árvore do projeto (ADR 0006, T2, T7, RB5, RB6, C4, C5, D4).
//
// - Nenhuma regra do núcleo é refeita aqui: o que existe, o que mudou, o estado de cada
//   pasta e a identidade da raiz vêm da `ProjectSession`. Esta camada só guarda a ORDEM
//   de exibição (T2: ordem do Finder, no Swift, fora da thread principal) e o estado
//   visual (expandido, "verificando" depois de 300 ms, "Demorando…" depois de 5 s).
// - Nomes ficam em `Data` (RB4): o nome exibido é derivado e nunca é chave. Caminhos para
//   abrir um arquivo são montados em bytes (`fileSystemRepresentation`), nunca por
//   `String`.
// - Ordem (T2): pastas primeiro, cada grupo pela comparação do Finder
//   (`localizedStandardCompare`, por `NSArray.sortedArray`). Empates (nomes que o Finder
//   considera iguais, como NFC e NFD) são desfeitos pelos bytes, para a ordem ser estável.
//   A primeira listagem e mudanças grandes são ordenadas inteiras; mudanças pequenas são
//   inseridas por busca binária com a mesma comparação.
// - Ritmo (T7): a primeira mudança depois de um período quieto é aplicada na hora; em
//   sequência, no máximo uma aplicação a cada ~100 ms (referência, não limite rígido).
//   Primeira listagem, remoções, substituições e erros nunca esperam.

import AppKit

// MARK: - Valores provisórios (não são decisão de produto)

/// Valores de desenvolvimento para o app abrir projetos. **Provisórios**: o intervalo
/// entre releituras (T4: 250 ms "a confirmar"), o intervalo e o tempo limite da conferência
/// da raiz (ADR 0005: "a cada poucos segundos", intervalo exato a definir), o limite de
/// listagens simultâneas e a reserva de descritores (C3: 265 provisória) continuam
/// abertos para decisão do fundador. Ficam todos aqui, num lugar só, para serem trocados
/// sem tocar no resto.
enum ProjectExplorerProvisional {
    static let observation = ProjectObservationSettings(relistInterval: 0.25, rootCheckInterval: 3, rootCheckTimeout: 5)
    static let maxConcurrentListings = 8
    static let descriptorReserve: UInt64 = 265
    /// Limite flexível de descritores pedido no lançamento (P9; decisão do fundador em
    /// 2026-11-28, valor provisório). O rígido nunca é alterado.
    static let descriptorSoftLimit: UInt64 = 2048
    /// Vagas para chamadas ao volume que podem ficar presas (P8; P7). Provisórias: 8 por
    /// montagem, 32 no app, folga de 8 para montagens sem vaga em uso, 8 conferências da
    /// raiz; descritores temporários: 96 das operações (32 × 3) e 16 das conferências
    /// (8 × 2). Pior caso: 40 threads e 112 descritores, dentro da reserva acima.
    static let blocking = ProjectBlockingLimits(perMount: 8, global: 32, headroom: 8, checks: 8,
                                                operationDescriptors: 96, checkDescriptors: 16)
}

/// Valores de interface aprovados no ADR 0006.
enum ProjectExplorerTiming {
    /// Limiar do "verificando" (seção 7, item 7).
    static let verifying = 0.3
    /// Detecção de lentidão da listagem: "Demorando…" (seção 7, item 6; não abandona).
    static let slowListing = 5.0
    /// Referência de agrupamento das atualizações (T7: ~10 por segundo).
    static let updateSpacing = 0.1
}

// MARK: - Nós

/// Um item da árvore. Criado em segundo plano na primeira listagem de uma pasta grande;
/// depois de entregue, só é lido e alterado na thread principal.
final class ProjectNode: NSObject, @unchecked Sendable {
    private(set) var name: Data
    private(set) var displayName: String
    private(set) var kind: ProjectEntry.Kind
    private(set) var fileID: UInt64
    /// Classificação pelas regras de exclusão (ADR 0007, Q5), vinda do núcleo.
    fileprivate(set) var exclusion: ProjectExclusion
    fileprivate(set) var exclusionRule: ProjectExclusionRule?
    fileprivate(set) weak var parent: ProjectNode?
    /// Pasta no modelo do núcleo (expandida e ainda conhecida).
    fileprivate(set) var folder: ProjectFolderID?
    /// Filhos em ordem de exibição, todos (inclusive os ocultados pelo Puga).
    fileprivate(set) var children: [ProjectNode] = []
    /// Filhos sem os ocultados pelo Puga (D4: `.git` e `.DS_Store`).
    fileprivate(set) var visibleChildren: [ProjectNode] = []
    /// Posições dos ocultados pelo Puga em `children` (no máximo duas).
    fileprivate(set) var hiddenIndices: [Int] = []
    /// Já houve uma listagem completa (nunca uma parcial, seção 7, item 6).
    fileprivate(set) var listed = false
    /// Expandida na interface (espelha o modelo do núcleo).
    fileprivate(set) var expanded = false
    fileprivate(set) var state: ProjectFolderState?
    fileprivate var expandedAt: Double?
    fileprivate var verifyingSince: Double?
    /// Estado mostrado na linha.
    fileprivate(set) var status: ProjectRowStatus = .none
    /// Listagem pendente (P8): aguardando vaga ou em execução.
    fileprivate(set) var phase: ProjectBlockingPhase?
    /// Linha "Carregando…", "Pasta vazia" ou o erro, como filho da pasta.
    private(set) lazy var placeholder = ProjectPlaceholder(owner: self)

    init(name: Data, kind: ProjectEntry.Kind, fileID: UInt64, parent: ProjectNode?,
         exclusion: ProjectExclusion = .none, rule: ProjectExclusionRule? = nil) {
        self.name = name
        self.displayName = String(decoding: name, as: UTF8.self)
        self.kind = kind
        self.fileID = fileID
        self.exclusion = exclusion
        self.exclusionRule = rule
        self.parent = parent
    }

    convenience init(_ key: ProjectSortKey, parent: ProjectNode?) {
        self.init(name: key.name, kind: key.kind, fileID: key.fileID, parent: parent, exclusion: key.exclusion, rule: key.rule)
    }

    var isFolder: Bool { kind == .folder }

    /// Ocultado pelo Puga (D4): fora da navegação normal, visível sob pedido. A lista
    /// (`.git`, `.DS_Store`) é definida no núcleo (ADR 0007, Q5).
    var isPugaHidden: Bool { exclusion == .hiddenByPuga }

    fileprivate func renamed(to key: ProjectSortKey) {
        name = key.name
        displayName = key.display as String
        kind = key.kind
        fileID = key.fileID
        exclusion = key.exclusion
        exclusionRule = key.rule
    }

    /// Renomeado ou substituído (busca por pasta conhecida): o mesmo nó, dados novos.
    fileprivate func adopt(_ other: ProjectNode) {
        name = other.name
        displayName = other.displayName
        kind = other.kind
        fileID = other.fileID
        exclusion = other.exclusion
        exclusionRule = other.exclusionRule
    }

    /// Nova classificação (regras de exclusão alteradas). Devolve se mudou.
    fileprivate func reclassify(_ e: ProjectEntry) -> Bool {
        guard exclusion != e.exclusion || exclusionRule != e.rule else { return false }
        exclusion = e.exclusion
        exclusionRule = e.rule
        return true
    }

    fileprivate func setChildren(_ kids: [ProjectNode]) {
        children = kids
        hiddenIndices = kids.indices.filter { kids[$0].isPugaHidden }
        if hiddenIndices.isEmpty {
            visibleChildren = kids
        } else {
            var v = kids
            for i in hiddenIndices.reversed() { v.remove(at: i) }
            visibleChildren = v
        }
    }

    /// Caminho relativo à raiz, em bytes.
    var components: [Data] {
        var out: [Data] = []
        var n: ProjectNode? = self
        while let node = n, node.parent != nil {
            out.append(node.name)
            n = node.parent
        }
        return out.reversed()
    }
}

/// Linha de estado dentro de uma pasta expandida, sem entradas para mostrar.
final class ProjectPlaceholder: NSObject, @unchecked Sendable {
    private(set) weak var owner: ProjectNode?
    init(owner: ProjectNode) { self.owner = owner }
}

/// Estado mostrado na linha de uma pasta.
enum ProjectRowStatus: Equatable {
    case none
    /// Expandida, sem listagem ainda, há mais de 300 ms.
    case loading
    /// Expandida, sem listagem ainda, há mais de 5 s (a listagem continua).
    case slow
    /// Marcada para releitura há mais de 300 ms (RB5).
    case verifying
    /// Pasta ampla além do orçamento do kqueue: sem observação (seção 6.2).
    case possiblyStale
    /// A listagem espera vaga: todas as vagas do volume estão ocupadas por chamadas que o
    /// sistema ainda não devolveu (P8).
    case waitingSlot
    case error(ProjectListError)

    /// Texto curto para a linha e para o VoiceOver.
    var text: String? {
        switch self {
        case .none: nil
        case .loading: "Carregando…"
        case .slow: "Demorando…"
        case .verifying: "Verificando…"
        case .possiblyStale: "Possivelmente desatualizada"
        case .waitingSlot: "Aguardando outras leituras deste volume"
        case .error(let e): Self.message(e)
        }
    }

    static func message(_ e: ProjectListError) -> String {
        switch e {
        case .permissionDenied: "Sem permissão"
        case .notFound: "Pasta não encontrada"
        case .notADirectory: "Não é uma pasta"
        case .volumeUnavailable: "Volume indisponível"
        case .notVerified: "Não verificada"
        case .io(let code): "Erro de leitura (\(code))"
        }
    }
}

// MARK: - Ordem do Finder (fora da thread principal)

/// Chave de ordenação: imutável, criada e usada na fila de ordenação.
final class ProjectSortKey: NSObject, @unchecked Sendable {
    let name: Data
    let display: NSString
    let kind: ProjectEntry.Kind
    let fileID: UInt64
    let exclusion: ProjectExclusion
    let rule: ProjectExclusionRule?

    init(_ e: ProjectEntry) {
        name = e.name
        display = String(decoding: e.name, as: UTF8.self) as NSString
        kind = e.kind
        fileID = e.fileID
        exclusion = e.exclusion
        rule = e.rule
    }

    /// Pastas primeiro; cada grupo na ordem do Finder; empate desfeito pelos bytes.
    @objc func finderCompare(_ other: ProjectSortKey) -> ComparisonResult {
        let a = kind == .folder, b = other.kind == .folder
        if a != b { return a ? .orderedAscending : .orderedDescending }
        let r = display.localizedStandardCompare(other.display as String)
        if r != .orderedSame { return r }
        if name == other.name { return .orderedSame }
        return name.lexicographicallyPrecedes(other.name) ? .orderedAscending : .orderedDescending
    }

    static func sorted(_ keys: [ProjectSortKey]) -> [ProjectSortKey] {
        // swiftlint:disable:next force_cast
        (keys as NSArray).sortedArray(using: #selector(finderCompare(_:))) as! [ProjectSortKey]
    }
}

/// Resultado da ordenação de uma pasta.
enum ProjectSortOutput: @unchecked Sendable {
    /// Lista inteira (primeira listagem ou mudança grande), com nós novos.
    case full([ProjectNode])
    /// Mudança pequena sobre a lista anterior: atualizações no lugar (índices antigos),
    /// remoções (índices antigos, crescentes) e inserções (índice no momento, em ordem).
    case ops(updated: [(Int, ProjectSortKey)], removed: [Int], inserted: [(Int, ProjectSortKey)], renamed: [ProjectRename])
    /// Mudança grande sobre uma lista anterior: a pasta foi reordenada inteira e comparada
    /// com a ordem anterior, em segundo plano. Atualizações no lugar (índices antigos),
    /// posições que saíram (antigas) e nós novos nas posições finais, crescentes. Assim a
    /// interface insere e remove linhas em vez de recarregar a pasta inteira (RB3).
    case diff(updated: [(Int, ProjectSortKey)], removed: IndexSet, inserted: [(Int, ProjectNode)], renamed: [ProjectRename])
    /// A pasta não está mais listada no núcleo.
    case gone
}

/// Ordena as pastas numa fila própria. Guarda a última ordem de cada pasta, para as
/// mudanças pequenas.
final class ProjectSorter: @unchecked Sendable {
    let queue = DispatchQueue(label: "dev.orka.projeto.ordem", qos: .userInitiated)
    /// Só tocado na fila.
    private var bases: [UInt32: (epoch: UInt64, keys: [ProjectSortKey])] = [:]
    /// Mudança maior que isto é reordenada inteira e comparada com a ordem anterior
    /// (`diff`), em segundo plano: a thread principal recebe as posições prontas.
    static let incrementalLimit = 256

    func forget(_ folder: UInt32) { queue.async { self.bases[folder] = nil } }

    func run(folder: UInt32, epoch: UInt64, change: ProjectFolderChange?, parent: ProjectNode,
             fetch: @escaping @Sendable () -> [ProjectEntry]?, done: @escaping @Sendable (ProjectSortOutput) -> Void) {
        queue.async { [self] in
            guard let entries = fetch() else {
                bases[folder] = nil
                done(.gone)
                return
            }
            if let change, !change.firstListing, let base = bases[folder], base.epoch == epoch,
               let out = incremental(base.keys, entries: entries, change: change) {
                bases[folder] = (epoch, out.keys)
                done(out.output)
                return
            }
            let keys = ProjectSortKey.sorted(entries.map(ProjectSortKey.init))
            if let base = bases[folder], base.epoch == epoch, !base.keys.isEmpty,
               let out = Self.diff(base.keys, keys, parent: parent, renamed: change?.renamed ?? []) {
                bases[folder] = (epoch, keys)
                done(out)
                return
            }
            bases[folder] = (epoch, keys)
            let nodes = keys.map { ProjectNode($0, parent: parent) }
            done(.full(nodes))
        }
    }

    /// Compara duas listas na mesma ordem, intercalando-as (a comparação desempata pelos
    /// bytes, então "igual" é o mesmo nome no mesmo grupo). `nil` se quase tudo mudou (aí a
    /// pasta é recarregada inteira).
    static func diff(_ old: [ProjectSortKey], _ new: [ProjectSortKey], parent: ProjectNode, renamed: [ProjectRename]) -> ProjectSortOutput? {
        var updated: [(Int, ProjectSortKey)] = []
        var removed = IndexSet()
        var inserted: [(Int, ProjectNode)] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            let c: ComparisonResult = i == old.count ? .orderedDescending : j == new.count ? .orderedAscending : old[i].finderCompare(new[j])
            switch c {
            case .orderedSame:
                if old[i].fileID != new[j].fileID || old[i].kind != new[j].kind || old[i].exclusion != new[j].exclusion || old[i].rule != new[j].rule { updated.append((i, new[j])) }
                i += 1; j += 1
            case .orderedAscending:
                removed.insert(i); i += 1
            case .orderedDescending:
                let k = new[j]
                inserted.append((j, ProjectNode(k, parent: parent)))
                j += 1
            }
        }
        guard removed.count < old.count else { return nil }
        return .diff(updated: updated, removed: removed, inserted: inserted, renamed: renamed)
    }

    /// Aplica a mudança por busca binária. `nil` se for grande ou se o resultado não bater
    /// com a listagem (aí a pasta é ordenada inteira).
    private func incremental(_ base: [ProjectSortKey], entries: [ProjectEntry], change: ProjectFolderChange) -> (keys: [ProjectSortKey], output: ProjectSortOutput)? {
        let size = change.created.count + change.removed.count + change.renamed.count * 2 + change.replaced.count
        guard size <= Self.incrementalLimit else { return nil }
        var removedNames = Set(change.removed)
        var insertNames = change.created
        for r in change.renamed {
            removedNames.insert(r.from)
            insertNames.append(r.to)
        }
        let replaced = Set(change.replaced)
        var needed = Set(insertNames)
        needed.formUnion(replaced)
        var found: [Data: ProjectEntry] = [:]
        if !needed.isEmpty {
            for e in entries where needed.contains(e.name) { found[e.name] = e }
        }
        var keys = base
        var updated: [(Int, ProjectSortKey)] = []
        var removed: [Int] = []
        for (i, k) in keys.enumerated() {
            if removedNames.contains(k.name) {
                removed.append(i)
            } else if replaced.contains(k.name) {
                guard let e = found[k.name] else { return nil }
                let key = ProjectSortKey(e)
                if (key.kind == .folder) == (k.kind == .folder) {
                    updated.append((i, key)) // mesmo grupo: mesma posição
                } else {
                    removed.append(i)
                    insertNames.append(k.name)
                }
            }
        }
        for (i, k) in updated { keys[i] = k }
        for i in removed.reversed() { keys.remove(at: i) }
        var inserted: [(Int, ProjectSortKey)] = []
        for name in insertNames {
            guard let e = found[name] else { return nil }
            let key = ProjectSortKey(e)
            var lo = 0, hi = keys.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if keys[mid].finderCompare(key) == .orderedAscending { lo = mid + 1 } else { hi = mid }
            }
            keys.insert(key, at: lo)
            inserted.append((lo, key))
        }
        guard keys.count == entries.count else { return nil }
        return (keys, .ops(updated: updated, removed: removed, inserted: inserted, renamed: change.renamed))
    }
}

// MARK: - Árvore (thread principal)

/// Quem mostra a árvore (uma barra lateral por janela-aba do projeto, D1).
@MainActor
protocol ProjectTreeObserver: AnyObject {
    /// Os filhos de `node` mudaram. `removed` são posições em `children` de antes,
    /// `inserted` posições em `children` de agora (um nó renomeado sai e entra);
    /// `oldHidden` são as posições dos ocultados pelo Puga antes. `reload` pede a recarga
    /// da pasta inteira (mudança grande, ou o estado da linha de placeholder mudou).
    func tree(_ tree: ProjectTree, childrenChanged node: ProjectNode, removed: IndexSet, inserted: IndexSet,
              oldHidden: [Int], reload: Bool)
    /// O estado das linhas mudou (sem mudar filhos).
    func tree(_ tree: ProjectTree, rowsChanged nodes: [ProjectNode])
    /// Expandir ou recolher, vindo de outra barra lateral do mesmo projeto.
    func tree(_ tree: ProjectTree, expansionChanged node: ProjectNode)
    /// Estado da raiz ou do projeto (cabeçalho).
    func treeHeaderChanged(_ tree: ProjectTree)
}

/// Estado do projeto inteiro, mostrado no cabeçalho da barra lateral.
enum ProjectHeaderStatus: Equatable {
    case none
    case opening
    case openFailed(String)
    /// Conferência em andamento há mais de 300 ms, ou árvore inteira a reler depois de
    /// uma perda ("Verificando…", sem concluir nada).
    case verifying
    /// A conferência da raiz espera vaga há mais de 300 ms: ainda não começou, não é C4 (P8).
    case waitingCheck
    /// Há leituras deste volume presas além do limite de lentidão, com a raiz respondendo:
    /// aviso neutro, não é C4 (P8).
    case someFoldersSlow
    case root(ProjectRootState)

    var text: String? {
        switch self {
        case .none: nil
        case .opening: "Abrindo…"
        case .openFailed(let m): m
        case .verifying: "Verificando…"
        case .waitingCheck: "Aguardando para verificar este volume."
        case .someFoldersSlow: "Algumas pastas deste volume estão demorando para responder."
        case .root(let s):
            switch s {
            case .found: nil
            case .replaced: "A pasta foi substituída. O projeto parou de listar; feche-o e abra a pasta de novo."
            case .notFound: "Pasta não encontrada."
            case .volumeGone: "Volume indisponível. A árvore abaixo pode não estar atual."
            case .notResponding: "O volume não responde. A árvore abaixo pode não estar atual."
            case .unverifiable(_, let code): "Não foi possível verificar a pasta (\(code))."
            }
        }
    }

    /// Efeito de segurança da desconexão (C4): a árvore deixa de ser apresentada como atual.
    var treeIsStale: Bool {
        switch self {
        case .root(.volumeGone), .root(.notResponding), .root(.replaced), .root(.notFound), .root(.unverifiable): true
        default: false
        }
    }
}

@MainActor
final class ProjectTree {
    let session: ProjectSession
    let root: ProjectNode
    private(set) var header: ProjectHeaderStatus = .none
    private(set) var isBroad = false
    private(set) var isOpen = false
    private(set) var isClosed = false

    private var folderNodes: [UInt32: ProjectNode] = [:]
    private var epochs: [UInt32: UInt64] = [:]
    private let sorter = ProjectSorter()
    private var observers: [ObjectIdentifier: Weak] = [:]
    private struct Weak { weak var value: (any ProjectTreeObserver)? }
    /// Seleção de cada barra lateral: preservada numa recarga inteira.
    private var retained: [ObjectIdentifier: [ProjectNode]] = [:]

    // Ritmo (T7).
    private var pending: [(UInt32, UInt64, ProjectSortOutput)] = []
    private var lastApply = -Double.infinity
    private var flushScheduled = false
    // Estados com limiar.
    private var statusTimer: Timer?
    private var rootCheckSlow = false
    private var rootCheckWaiting = false
    /// Último resumo das listagens pendentes (P8).
    private(set) var blocking = ProjectBlockingSummary()
    private var verifyingAllSince: Double?

    // Instrumentação (testes e medições).
    private(set) var appliedUpdates = 0
    private(set) var fullSorts = 0
    private(set) var incrementalUpdates = 0
    /// Reclassificações aplicadas (regras de exclusão alteradas, ADR 0007).
    private(set) var reclassifications = 0
    /// Duração da última aplicação na thread principal (s).
    private(set) var lastApplyDuration = 0.0
    private(set) var maxApplyDuration = 0.0
    /// Pastas com ordenação em andamento.
    private(set) var sortsInFlight = 0

    init(session: ProjectSession) {
        self.session = session
        root = ProjectNode(name: Data(), kind: .folder, fileID: 0, parent: nil)
        root.folder = .root
        root.expanded = true
        root.expandedAt = now
        folderNodes[0] = root
        session.onOpened = { [weak self] r in self?.opened(r) }
        session.onChange = { [weak self] c in self?.received(c) }
        session.onRootState = { [weak self] s in self?.rootState(s) }
        session.onRootCheckSlow = { [weak self] in self?.rootSlow() }
        session.onRootCheckWaiting = { [weak self] in self?.rootWaiting() }
        session.onActivity = { [weak self] in self?.activity() }
        scheduleStatus(after: ProjectExplorerTiming.verifying)
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func addObserver(_ o: any ProjectTreeObserver) { observers[ObjectIdentifier(o)] = Weak(value: o) }
    func removeObserver(_ o: any ProjectTreeObserver) {
        observers[ObjectIdentifier(o)] = nil
        retained[ObjectIdentifier(o)] = nil
    }
    private func each(_ body: (any ProjectTreeObserver) -> Void) {
        for w in observers.values { if let o = w.value { body(o) } }
    }

    /// A barra lateral informa a própria seleção (preservada numa recarga inteira).
    func setSelection(_ nodes: [ProjectNode], from o: any ProjectTreeObserver) { retained[ObjectIdentifier(o)] = nodes }

    /// Nome da raiz para o título (último caminho conferido).
    var rootName: String {
        let path = session.rootPath
        let last = path.split(separator: UInt8(ascii: "/")).last.map { Data($0) } ?? path
        return last.isEmpty ? "/" : String(decoding: last, as: UTF8.self)
    }

    // MARK: Abertura e raiz

    private func opened(_ r: Result<ProjectBroadKind?, ProjectOpenError>) {
        switch r {
        case .success(let kind):
            isOpen = true
            isBroad = kind != nil
            header = .none
            each { $0.treeHeaderChanged(self) } // também avisa a classificação (pasta ampla)
        case .failure(let e):
            let text: String = switch e {
            case .notADirectory: "Não é uma pasta."
            case .notFound: "Pasta não encontrada."
            case .permissionDenied: "Sem permissão para abrir a pasta."
            case .other(let code): "Não foi possível abrir a pasta (\(code))."
            case .notVerified(let s): ProjectHeaderStatus.root(s).text ?? "Não foi possível verificar a pasta."
            }
            setHeader(.openFailed(text))
            refreshStatus(root)
        }
    }

    private func rootState(_ s: ProjectRootState) {
        rootCheckSlow = false
        rootCheckWaiting = false
        if case .found = s {
            // Caminho novo (raiz movida): só o rótulo muda; o resto vem pelas releituras.
            setHeader(headerForTree())
        } else {
            setHeader(.root(s))
        }
    }

    private func rootSlow() {
        rootCheckSlow = true
        rootCheckWaiting = false // começou a executar
        if !header.treeIsStale { setHeader(.verifying) }
    }

    private func rootWaiting() {
        rootCheckWaiting = true
        if !header.treeIsStale { setHeader(headerForTree()) }
    }

    private func headerForTree() -> ProjectHeaderStatus {
        if rootCheckSlow { return .verifying }
        // Vale até a conferência começar (rootSlow) ou terminar (rootState); não depende do
        // resumo de estados, que pode estar velho num projeto sem listagens em andamento.
        if rootCheckWaiting { return .waitingCheck }
        if let since = verifyingAllSince, now - since >= ProjectExplorerTiming.verifying { return .verifying }
        if blocking.slow > 0 { return .someFoldersSlow }
        return .none
    }

    /// "Atualizar" só sem listagem pendente na pasta (P8, regra A): enquanto a anterior não
    /// volta, uma nova não faria nada além de esperar junto.
    func canRefresh(_ node: ProjectNode) -> Bool { node.folder != nil && node.phase == nil && isOpen && !header.treeIsStale }

    private func setHeader(_ h: ProjectHeaderStatus) {
        guard h != header else { return }
        header = h
        each { $0.treeHeaderChanged(self) }
    }

    /// "Tentar de novo" para a raiz: só quando não há conferência pendente (C4).
    var canRetryRoot: Bool {
        guard isOpen, !session.isRootCheckPending else { return false }
        if case .root(let s) = header, s != .notResponding { return true }
        return false
    }

    func retryRoot() {
        guard canRetryRoot else { return }
        session.checkRoot()
        each { $0.treeHeaderChanged(self) }
    }

    // MARK: Pedidos da interface

    /// Expande no modelo (idempotente). Falso se a pasta não pode ser expandida.
    @discardableResult
    func expand(_ node: ProjectNode) -> Bool {
        guard node.isFolder, !isClosed else { return false }
        if node.expanded { return true }
        guard let parent = node.parent, let parentFolder = parent.folder,
              let id = try? session.expand(parentFolder, name: node.name) else { return false }
        node.expanded = true
        node.expandedAt = now
        if node.folder != id {
            node.folder = id
            folderNodes[id.raw] = node
        }
        if let st = session.state(id), st.listed, !node.listed {
            // Já listada no núcleo (projeto comum, pasta recolhida e expandida de novo).
            enqueueSort(node, change: nil)
        }
        refreshStatus(node)
        each { $0.tree(self, expansionChanged: node) }
        scheduleStatus(after: ProjectExplorerTiming.verifying)
        return true
    }

    func collapse(_ node: ProjectNode) {
        guard node.expanded, node !== root, let folder = node.folder else { return }
        node.expanded = false
        node.expandedAt = nil
        let gone = (try? session.collapse(folder)) ?? []
        // Pasta ampla (C5): a pasta e os descendentes saem do modelo; expandir de novo relê.
        for id in gone { drop(id) }
        refreshStatus(node)
        each { $0.tree(self, expansionChanged: node) }
    }

    /// "Atualizar" (pasta possivelmente desatualizada, ou qualquer pasta listada).
    func refresh(_ node: ProjectNode) {
        guard let folder = node.folder, !isClosed, canRefresh(node) else { return }
        try? session.refresh(folder)
        node.verifyingSince = now
        scheduleStatus(after: ProjectExplorerTiming.verifying)
    }

    /// Caminho de um item em bytes (raiz atual + componentes), para abrir ou mostrar no
    /// Finder. Nunca passa por `String`.
    func path(of node: ProjectNode) -> Data {
        var p = session.rootPath
        for c in node.components {
            if p.last != UInt8(ascii: "/") { p.append(UInt8(ascii: "/")) }
            p.append(c)
        }
        return p
    }

    func url(of node: ProjectNode) -> URL {
        var p = path(of: node)
        p.append(0)
        return p.withUnsafeBytes {
            URL(fileURLWithFileSystemRepresentation: $0.bindMemory(to: CChar.self).baseAddress!, isDirectory: node.isFolder, relativeTo: nil)
        }
    }

    /// O placeholder da pasta aparece (sem entradas para mostrar, ou à espera).
    func showsPlaceholder(_ node: ProjectNode, showHidden: Bool) -> Bool {
        guard node.expanded else { return false }
        if !node.listed { return node.status != .none || node.state?.error != nil }
        return (showHidden ? node.children : node.visibleChildren).isEmpty
    }

    func placeholderText(_ node: ProjectNode) -> String {
        if !node.listed {
            if let e = node.state?.error { return ProjectRowStatus.message(e) }
            return node.status.text ?? ""
        }
        return "Pasta vazia"
    }

    // MARK: Encerramento

    /// Encerra (T5): nada mais chega à árvore; a sessão para a observação e libera tudo.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        isOpen = false
        statusTimer?.invalidate()
        statusTimer = nil
        pending.removeAll()
        session.close()
        observers.removeAll()
        retained.removeAll()
    }

    // MARK: Mudanças do núcleo

    private func received(_ c: ProjectChangeSet) {
        guard !isClosed else { return }
        for f in c.folders {
            guard let node = folderNodes[f.folder.raw] else { continue }
            enqueueSort(node, change: f)
        }
        for id in c.dropped { drop(id) }
        for id in c.reclassified {
            guard let node = folderNodes[id.raw] else { continue }
            enqueueReclassify(node)
        }
        var touched = Set(c.folders.map(\.folder.raw))
        touched.formUnion(c.errors.keys.map(\.raw))
        requestStates(touched.compactMap { folderNodes[$0] }, all: true)
    }

    private func enqueueSort(_ node: ProjectNode, change: ProjectFolderChange?) {
        guard let folder = node.folder else { return }
        let epoch = epochs[folder.raw, default: 0]
        let session = self.session
        sortsInFlight += 1
        // Primeira listagem, remoções, substituições: na hora (T7).
        let urgent = change == nil || change!.firstListing || !node.listed || !change!.removed.isEmpty || !change!.replaced.isEmpty
        sorter.run(folder: folder.raw, epoch: epoch, change: node.listed ? change : nil, parent: node,
                   fetch: { session.entriesOffMain(folder) }) { [weak self] out in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.sorted(folder.raw, epoch, out, urgent: urgent) }
            }
        }
    }

    /// Regras de exclusão alteradas (ADR 0007, Q5): a classificação das entradas da pasta
    /// é relida fora da thread principal, na fila de ordenação (depois das ordenações já
    /// pedidas), e só as linhas que mudaram são redesenhadas. A ordem não muda.
    private func enqueueReclassify(_ node: ProjectNode) {
        guard let folder = node.folder else { return }
        let epoch = epochs[folder.raw, default: 0]
        let session = self.session
        sorter.queue.async { [weak self] in
            guard let entries = session.entriesOffMain(folder) else { return }
            let byName = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.reclassified(folder.raw, epoch, byName) }
            }
        }
    }

    private func reclassified(_ folder: UInt32, _ epoch: UInt64, _ byName: [Data: ProjectEntry]) {
        guard !isClosed, epochs[folder, default: 0] == epoch, let node = folderNodes[folder] else { return }
        var rows: [ProjectNode] = []
        for c in node.children {
            if let e = byName[c.name], c.reclassify(e) { rows.append(c) }
        }
        reclassifications += 1
        if !rows.isEmpty { each { $0.tree(self, rowsChanged: rows) } }
    }

    private func sorted(_ folder: UInt32, _ epoch: UInt64, _ out: ProjectSortOutput, urgent: Bool) {
        sortsInFlight -= 1
        guard !isClosed else { return }
        pending.append((folder, epoch, out))
        if urgent || now - lastApply >= ProjectExplorerTiming.updateSpacing {
            flush()
        } else if !flushScheduled {
            flushScheduled = true
            let delay = max(0, lastApply + ProjectExplorerTiming.updateSpacing - now)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    self?.flushScheduled = false
                    self?.flush()
                }
            }
        }
    }

    /// Aplica, em ordem, tudo o que já foi ordenado.
    private func flush() {
        guard !isClosed, !pending.isEmpty else { return }
        let start = now
        let batch = pending
        pending.removeAll()
        for (folder, epoch, out) in batch {
            guard epochs[folder, default: 0] == epoch, let node = folderNodes[folder] else { continue }
            apply(out, to: node)
        }
        lastApply = now
        lastApplyDuration = lastApply - start
        maxApplyDuration = max(maxApplyDuration, lastApplyDuration)
    }

    private func apply(_ out: ProjectSortOutput, to node: ProjectNode) {
        let old = node.children // só lido para os nós a preservar
        let oldHidden = node.hiddenIndices
        let oldPlaceholderShown = showsPlaceholder(node, showHidden: true)
        let oldPlaceholderVisible = showsPlaceholder(node, showHidden: false)
        var removed = IndexSet()
        var inserted = IndexSet()
        var reload = false
        var updatedRows: [ProjectNode] = []
        switch out {
        case .gone:
            return
        case .full(let fresh):
            fullSorts += 1
            reload = true
            // Nós a preservar: pastas no modelo (expansão) e a seleção das barras laterais.
            var keep: [Data: ProjectNode] = [:]
            var keepFolders: [UInt64: ProjectNode] = [:]
            let selected = Set(retained.values.joined().map(ObjectIdentifier.init))
            for n in old where n.folder != nil || selected.contains(ObjectIdentifier(n)) {
                keep[n.name] = n
                if n.folder != nil { keepFolders[n.fileID] = n }
            }
            var kids = fresh
            if !keep.isEmpty {
                for i in kids.indices {
                    let k = kids[i]
                    if let n = keep.removeValue(forKey: k.name) ?? (k.isFolder ? keepFolders[k.fileID].flatMap({ keep.removeValue(forKey: $0.name) }) : nil) {
                        if n.isFolder != k.isFolder { continue } // tipo mudou: item novo
                        n.adopt(k)
                        kids[i] = n
                    }
                }
            }
            node.setChildren(kids)
            node.listed = true
        case .ops(let updated, let removedIdx, let insertedOps, let renamed):
            incrementalUpdates += 1
            var kids = node.children
            for (i, key) in updated {
                let n = kids[i]
                n.renamed(to: key)
                updatedRows.append(n)
            }
            var gone: [Data: ProjectNode] = [:]
            for i in removedIdx.reversed() {
                let n = kids.remove(at: i)
                gone[n.name] = n
            }
            removed = IndexSet(removedIdx)
            var from: [Data: Data] = [:]
            for r in renamed { from[r.to] = r.from }
            // Posições finais: uma inserção desloca as anteriores que ficam depois dela.
            var finals: [Int] = []
            if insertedOps.count > 512 { reload = true }
            for (i, key) in insertedOps {
                if !reload {
                    for j in finals.indices where finals[j] >= i { finals[j] += 1 }
                    finals.append(i)
                }
                let n: ProjectNode
                if let f = from[key.name], let reused = gone.removeValue(forKey: f) {
                    reused.renamed(to: key) // renomeado: o mesmo nó (expansão e seleção acompanham)
                    n = reused
                } else {
                    n = ProjectNode(key, parent: node)
                }
                kids.insert(n, at: i)
            }
            inserted = IndexSet(finals)
            node.setChildren(kids)
        case .diff(let updated, let removedSet, let insertedNodes, let renamed):
            incrementalUpdates += 1
            let kids = node.children
            for (i, key) in updated {
                kids[i].renamed(to: key)
                updatedRows.append(kids[i])
            }
            // Nós a preservar entre os que saíram: pastas no modelo e a seleção (uma pasta
            // renomeada volta como o mesmo nó).
            let selected = Set(retained.values.joined().map(ObjectIdentifier.init))
            var goneByName: [Data: ProjectNode] = [:]
            var goneFolders: [UInt64: ProjectNode] = [:]
            var remaining: [ProjectNode] = []
            remaining.reserveCapacity(kids.count - removedSet.count)
            for (i, n) in kids.enumerated() {
                if removedSet.contains(i) {
                    if n.folder != nil || selected.contains(ObjectIdentifier(n)) {
                        goneByName[n.name] = n
                        if n.folder != nil { goneFolders[n.fileID] = n }
                    }
                } else {
                    remaining.append(n)
                }
            }
            var from: [Data: Data] = [:]
            for r in renamed { from[r.to] = r.from }
            var result: [ProjectNode] = []
            result.reserveCapacity(remaining.count + insertedNodes.count)
            var r = 0
            for (final, fresh) in insertedNodes {
                while result.count < final { result.append(remaining[r]); r += 1 }
                var n = fresh
                if !goneByName.isEmpty {
                    let byRename = from[fresh.name].flatMap { goneByName.removeValue(forKey: $0) }
                    let byID = fresh.isFolder ? goneFolders[fresh.fileID].flatMap { goneByName.removeValue(forKey: $0.name) } : nil
                    if let reused = byRename ?? byID, reused.isFolder == fresh.isFolder {
                        reused.adopt(fresh)
                        n = reused
                    }
                }
                result.append(n)
            }
            result.append(contentsOf: remaining[r...])
            removed = removedSet
            inserted = IndexSet(insertedNodes.map(\.0))
            node.setChildren(result)
            node.listed = true
        }
        appliedUpdates += 1
        applyState(node, node.state, notify: false) // estado conhecido agora; o atual chega em seguida
        refreshStatus(node)
        let placeholderChanged = oldPlaceholderShown != showsPlaceholder(node, showHidden: true)
            || oldPlaceholderVisible != showsPlaceholder(node, showHidden: false)
        each { $0.tree(self, childrenChanged: node, removed: removed, inserted: inserted, oldHidden: oldHidden, reload: reload || placeholderChanged) }
        var rows = updatedRows
        rows.append(node)
        each { $0.tree(self, rowsChanged: rows) }
    }

    /// A pasta saiu do modelo (apagada, ou recolhida numa pasta ampla).
    private func drop(_ id: ProjectFolderID) {
        guard let node = folderNodes.removeValue(forKey: id.raw), node !== root else { return }
        epochs[id.raw, default: 0] += 1
        sorter.forget(id.raw)
        for c in node.children where c.folder != nil { if let f = c.folder { drop(f) } }
        let hadChildren = !node.children.isEmpty
        let wasExpanded = node.expanded
        node.folder = nil
        node.listed = false
        node.expanded = false
        node.state = nil
        node.status = .none
        node.setChildren([])
        if wasExpanded || hadChildren {
            each {
                $0.tree(self, childrenChanged: node, removed: [], inserted: [], oldHidden: [], reload: true)
                $0.tree(self, expansionChanged: node)
            }
        }
    }

    // MARK: Estados com limiar (RB5, seção 7, itens 6 e 7)

    private func activity() {
        // Releituras a caminho: registra quem está verificando agora; mostra depois de 300 ms.
        updateAllStates()
        scheduleStatus(after: ProjectExplorerTiming.verifying)
    }

    private func updateVerifyingAll(_ verifyingAll: Bool) {
        if verifyingAll {
            if verifyingAllSince == nil { verifyingAllSince = now }
        } else {
            verifyingAllSince = nil
        }
        if isOpen, !header.treeIsStale { setHeader(headerForTree()) }
    }

    private var isOpenFailed: Bool { if case .openFailed = header { true } else { false } }

    private func updateAllStates() {
        requestStates(folderNodes.values.filter { $0.expanded || $0.state?.verifying == true }, all: true)
    }

    // Consultas de estado fora da thread principal (RB3): a consulta ao núcleo espera a
    // trava do modelo, que a fila de trabalho segura enquanto aplica listagens grandes.
    // Os pedidos são agrupados; o resultado volta à thread principal.
    private let stateQueue = DispatchQueue(label: "dev.orka.projeto.estados", qos: .userInitiated)
    private var pendingStates: [ObjectIdentifier: ProjectNode] = [:]
    private var pendingVerifyingAll = false
    private var stateFetchInFlight = false
    /// Consultas de estado feitas (testes).
    private(set) var stateFetches = 0

    /// Pede o estado da pasta ao núcleo (fora da thread principal) e recalcula a linha.
    private func refreshStatus(_ node: ProjectNode) { requestStates([node], all: false) }

    private func requestStates(_ nodes: [ProjectNode], all: Bool) {
        guard !isClosed else { return }
        for n in nodes { pendingStates[ObjectIdentifier(n)] = n }
        if all { pendingVerifyingAll = true }
        if !stateFetchInFlight { startStateFetch() }
    }

    private func startStateFetch() {
        let nodes = Array(pendingStates.values)
        let all = pendingVerifyingAll
        pendingStates.removeAll()
        pendingVerifyingAll = false
        guard !nodes.isEmpty || all else { return }
        stateFetchInFlight = true
        stateFetches += 1
        let ids = nodes.map(\.folder)
        let session = self.session
        stateQueue.async { [weak self] in
            let states = ids.map { $0.flatMap { session.stateOffMain($0) } }
            let phases = ids.map { $0.flatMap { session.phaseOffMain($0) } }
            let verifyingAll: Bool? = all ? session.isVerifyingAllOffMain : nil
            let summary = session.blockingSummaryOffMain(slowAfter: ProjectExplorerTiming.slowListing)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.statesArrived(nodes, ids, states, phases, verifyingAll, summary) }
            }
        }
    }

    private func statesArrived(_ nodes: [ProjectNode], _ ids: [ProjectFolderID?], _ states: [ProjectFolderState?],
                               _ phases: [ProjectBlockingPhase?], _ verifyingAll: Bool?, _ summary: ProjectBlockingSummary) {
        stateFetchInFlight = false
        guard !isClosed else { return }
        let summaryChanged = summary != blocking
        blocking = summary
        for (i, n) in nodes.enumerated() where n.folder == ids[i] {
            n.phase = phases[i]
            applyState(n, states[i])
        }
        if let verifyingAll { updateVerifyingAll(verifyingAll) } else if summaryChanged, isOpen, !header.treeIsStale { setHeader(headerForTree()) }
        if summary.running + summary.waiting > 0 || summary.checkWaiting { scheduleStatus(after: ProjectExplorerTiming.verifying) }
        if !pendingStates.isEmpty || pendingVerifyingAll { startStateFetch() }
    }

    /// Recalcula a linha com o estado recebido; avisa as barras laterais se mudou.
    private func applyState(_ node: ProjectNode, _ fetched: ProjectFolderState?, notify: Bool = true) {
        let oldStatus = node.status
        let oldShown = showsPlaceholder(node, showHidden: true)
        let oldVisible = showsPlaceholder(node, showHidden: false)
        if node.folder != nil, let st = fetched {
            node.state = st
            if st.verifying {
                if node.verifyingSince == nil { node.verifyingSince = now }
            } else {
                node.verifyingSince = nil
            }
        } else if node.folder == nil {
            node.state = nil
            node.verifyingSince = nil
        }
        node.status = computeStatus(node)
        guard notify else { return }
        let placeholderChanged = oldShown != showsPlaceholder(node, showHidden: true) || oldVisible != showsPlaceholder(node, showHidden: false)
        if placeholderChanged {
            each { $0.tree(self, childrenChanged: node, removed: [], inserted: [], oldHidden: [], reload: true) }
        }
        if placeholderChanged || oldStatus != node.status { each { $0.tree(self, rowsChanged: [node]) } }
    }

    private func computeStatus(_ node: ProjectNode) -> ProjectRowStatus {
        guard node.isFolder, node.folder != nil, let st = node.state else { return .none }
        if let e = st.error { return .error(e) }
        let t = now
        if case .waiting(let since)? = node.phase, t - since >= ProjectExplorerTiming.verifying { return .waitingSlot }
        if node.expanded && !node.listed {
            let since = node.expandedAt ?? t
            if t - since >= ProjectExplorerTiming.slowListing { return .slow }
            if t - since >= ProjectExplorerTiming.verifying { return .loading }
            return .none
        }
        if st.verifying, let since = node.verifyingSince, t - since >= ProjectExplorerTiming.verifying { return .verifying }
        if st.observation == .notObserved && (node.expanded || node === root) { return .possiblyStale }
        return .none
    }

    private func scheduleStatus(after delay: Double) {
        guard !isClosed else { return }
        let fire = Date().addingTimeInterval(delay)
        if let t = statusTimer, t.isValid, t.fireDate <= fire { return }
        statusTimer?.invalidate()
        let t = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.statusTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        statusTimer = t
    }

    private func statusTick() {
        statusTimer = nil
        guard !isClosed else { return }
        updateAllStates()
        // Enquanto houver pasta esperando ou verificando, volta a olhar (só durante atividade).
        let t = now
        var next: Double?
        for n in folderNodes.values {
            if n.expanded && !n.listed, n.state?.error == nil, let since = n.expandedAt {
                let d = t - since < ProjectExplorerTiming.verifying ? since + ProjectExplorerTiming.verifying - t
                    : (t - since < ProjectExplorerTiming.slowListing ? since + ProjectExplorerTiming.slowListing - t : nil)
                if let d { next = min(next ?? d, d) }
            }
            if n.state?.verifying == true { next = min(next ?? ProjectExplorerTiming.verifying, ProjectExplorerTiming.verifying) }
        }
        if verifyingAllSince != nil { next = min(next ?? ProjectExplorerTiming.verifying, ProjectExplorerTiming.verifying) }
        if !isOpen && !isOpenFailed { setHeader(.opening) } // abertura passou de 300 ms
        if let next { scheduleStatus(after: max(0.01, next)) }
    }

    // MARK: Consultas (testes)

    func node(for folder: ProjectFolderID) -> ProjectNode? { folderNodes[folder.raw] }
    var expandedFolderCount: Int { folderNodes.values.filter(\.expanded).count }
}
