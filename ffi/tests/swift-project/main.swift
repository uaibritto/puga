// Bloco 8, P2: teste da fronteira do projeto, Swift → Rust → Swift, com os bindings
// gerados pelo UniFFI. Confere: nomes e caminhos em bytes (comparados com o readdir do
// próprio Swift, nunca como String), erros tipados, conferência da raiz, listagens em
// threads de fundo, lote de caminhos de evento, orçamento, encerramento e tempos.

import Darwin
import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ condition: Bool, _ what: String) {
    if condition {
        passes += 1
        print("ok   \(what)")
    } else {
        failures += 1
        print("FALHA \(what)")
    }
}

func bytes(_ url: URL) -> Data {
    url.withUnsafeFileSystemRepresentation { Data(bytes: $0!, count: strlen($0!)) }
}

func url(_ data: Data) -> URL {
    data.withUnsafeBytes { raw in
        URL(fileURLWithFileSystemRepresentation: raw.bindMemory(to: CChar.self).baseAddress!, isDirectory: true, relativeTo: nil)
    }
}

func pack(_ names: [Data]) -> Data {
    var out = Data()
    for n in names {
        var len = UInt32(n.count).littleEndian
        out.append(Data(bytes: &len, count: 4))
        out.append(n)
    }
    return out
}

func unpackNames(_ d: Data) -> [Data] {
    var out: [Data] = []
    var i = d.startIndex
    while i < d.endIndex {
        let len = Int(d[i..<i + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        out.append(d[i + 4..<i + 4 + len])
        i += 4 + len
    }
    return out
}

struct RawEntry: Hashable { let kind: UInt8; let id: UInt64; let name: Data }

func unpackEntries(_ d: Data) -> [RawEntry] {
    var out: [RawEntry] = []
    var i = d.startIndex
    while i < d.endIndex {
        let kind = d[i]
        let id = d[i + 1..<i + 9].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        let len = Int(d[i + 9..<i + 13].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        out.append(RawEntry(kind: kind, id: id, name: Data(d[i + 13..<i + 13 + len])))
        i += 13 + len
    }
    return out
}

/// Nomes em bytes pelo readdir do Swift: a verdade, sem passar por String.
func readdirNames(_ dir: URL) -> Set<Data> {
    var out = Set<Data>()
    guard let d = opendir(dir.path) else { return out }
    defer { closedir(d) }
    while let e = readdir(d) {
        var entry = e.pointee
        let len = Int(entry.d_namlen)
        let name = withUnsafeBytes(of: &entry.d_name) { Data($0.prefix(len)) }
        if name != Data(".".utf8) && name != Data("..".utf8) { out.insert(name) }
    }
    return out
}

/// Roda os pedidos em threads de fundo (como o app fará) e aplica o lote.
final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ProjectListing] = []
    func add(_ l: ProjectListing) { lock.lock(); items.append(l); lock.unlock() }
    var all: [ProjectListing] { lock.lock(); defer { lock.unlock() }; return items }
}

@discardableResult
func sync(_ model: ProjectModel, _ root: ProjectRoot) -> ProjectChanges {
    let reqs = model.takeRequests()
    let results = Results()
    DispatchQueue.concurrentPerform(iterations: reqs.count) { i in results.add(root.list(request: reqs[i])) }
    return model.apply(listings: results.all)
}

func ms(_ start: UInt64) -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6 }
func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

let fm = FileManager.default
// Caminho canônico pelo realpath: o `resolvingSymlinksInPath` do Foundation tira o
// "/private" de /private/var e devolve um caminho que ainda passa por um link.
let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orka-ffi-p2-\(getpid())")
try? fm.removeItem(at: tmp)
try! fm.createDirectory(at: tmp, withIntermediateDirectories: true)
let base = URL(fileURLWithPath: String(cString: realpath(tmp.path, nil)!), isDirectory: true)
defer { try? fm.removeItem(at: base) }
let rootURL = base.appendingPathComponent("projeto com espaço")
try! fm.createDirectory(at: rootURL, withIntermediateDirectories: true)

// Nomes criados pelos bytes exatos (NFC, NFD de outro nome, emoji, CJK).
let names: [Data] = [Data("caf\u{e9}".utf8), Data("re\u{301}sume\u{301}.rs".utf8), Data("🦀.rs".utf8), Data("漢字".utf8), Data("main.rs".utf8)]
for n in names {
    var p = bytes(rootURL); p.append(UInt8(ascii: "/")); p.append(n); p.append(0)
    p.withUnsafeBytes { raw in
        let c = raw.bindMemory(to: CChar.self).baseAddress!
        if n.starts(with: Data("caf".utf8)) || n == Data("漢字".utf8) { mkdir(c, 0o755) } else { close(open(c, O_CREAT | O_WRONLY, 0o644)) }
    }
}
try! fm.createDirectory(at: rootURL.appendingPathComponent("trancada"), withIntermediateDirectories: false)
try! fm.createSymbolicLink(at: base.appendingPathComponent("atalho"), withDestinationURL: rootURL)

// --- Raiz -----------------------------------------------------------------------------
do {
    _ = try ProjectRoot.open(path: bytes(base.appendingPathComponent("atalho")))
    check(false, "raiz por link deveria ser recusada")
} catch RootOpenFailure.NotADirectory {
    check(true, "raiz por link recusada (NotADirectory), nunca seguida")
} catch { check(false, "erro inesperado: \(error)") }

let root = try! ProjectRoot.open(path: bytes(rootURL))
let notVerified = ProjectModel(broad: false, budget: ProjectBudget(capacity: 0))
let early = root.list(request: notVerified.takeRequests()[0])
check(early.failure() == .notVerified, "sem conferência, nada é listado")
notVerified.close()
if case .found(let path, let moved) = root.check() {
    check(path == bytes(rootURL) && !moved, "raiz conferida, caminho em bytes")
} else { check(false, "raiz conferida") }
check(root.broadKind(home: bytes(URL(fileURLWithPath: NSHomeDirectory()))) == nil, "pasta temporária não é ampla")
let rootSlash = try! ProjectRoot.open(path: Data("/".utf8))
_ = rootSlash.check()
check(rootSlash.broadKind(home: bytes(URL(fileURLWithPath: NSHomeDirectory()))) == .systemRoot, "\"/\" é ampla")

// --- Modelo, listagem em fundo, bytes -----------------------------------------------
let budget = ProjectBudget(capacity: 0)
let model = ProjectModel(broad: false, budget: budget)
let first = sync(model, root)
check(first.folders.count == 1 && first.folders[0].firstListing, "primeira listagem da raiz")
let listed = Set(unpackEntries(model.entries(id: 0)!).map(\.name))
check(listed == readdirNames(rootURL), "entradas com os bytes do readdir (NFC, NFD, emoji, CJK), sem normalização")
check(Set(unpackNames(first.folders[0].created)) == listed, "mudanças com os mesmos bytes")

do {
    _ = try model.expand(parent: 0, name: Data("main.rs".utf8))
    check(false, "arquivo não se expande")
} catch ModelFailure.NotExpandable { check(true, "arquivo não se expande (NotExpandable)") } catch { check(false, "\(error)") }

let cafe = try! model.expand(parent: 0, name: names[0])
check(model.components(id: cafe).map(unpackNames) == [names[0]], "componentes em bytes")

// Erro nunca vira lista vazia.
chmod(rootURL.appendingPathComponent("trancada").path, 0o000)
let locked = try! model.expand(parent: 0, name: Data("trancada".utf8))
let lockedChanges = sync(model, root)
chmod(rootURL.appendingPathComponent("trancada").path, 0o755)
check(lockedChanges.errors.contains { $0.folder == locked && $0.error == .permissionDenied }, "sem permissão: erro tipado")
check(model.entries(id: locked) == nil && model.status(id: locked).error == .permissionDenied, "sem permissão: sem entradas, estado próprio")

// --- Lote de caminhos de evento ---------------------------------------------------------
try! fm.moveItem(at: rootURL.appendingPathComponent("main.rs"), to: rootURL.appendingPathComponent("lib.rs"))
var ev = bytes(rootURL); ev.append(contentsOf: Array("/main.rs".utf8))
let marked = try! model.markDirtyPaths(rootPath: bytes(rootURL), packedPaths: pack([ev, Data("/fora/da/raiz/x".utf8)]))
check(marked == 1, "lote de eventos: o caminho de fora é descartado")
let renamed = sync(model, root)
check(renamed.folders.first.map { unpackNames($0.renamed) } == [Data("main.rs".utf8), Data("lib.rs".utf8)], "renomeação atravessa em bytes")
do {
    _ = try model.markDirtyPaths(rootPath: bytes(rootURL), packedPaths: Data([9, 0, 0, 0, 1]))
    check(false, "lote malformado deveria falhar")
} catch ModelFailure.Malformed { check(true, "lote malformado: erro tipado, sem pânico") } catch { check(false, "\(error)") }

// --- Raiz movida: acompanhada pela identidade --------------------------------------------
let movedURL = base.appendingPathComponent("projeto-movido")
try! fm.moveItem(at: rootURL, to: movedURL)
if case .found(let path, let moved) = root.check() {
    check(moved && path == bytes(movedURL), "raiz movida: acompanhada pela identidade")
} else { check(false, "raiz movida") }
model.signalLoss()
check(model.isVerifyingAll(), "perda: árvore verificando")
sync(model, root)
check(!model.isVerifyingAll() && Set(unpackEntries(model.entries(id: 0)!).map(\.name)) == readdirNames(movedURL), "releitura pelo descritor conferido depois da movimentação")
try! fm.removeItem(at: movedURL)
try! fm.createDirectory(at: movedURL, withIntermediateDirectories: false)
if case .replaced = root.check() { check(true, "pasta substituída: nunca aceita") } else { check(false, "pasta substituída") }
_ = model.markDirty(id: 0)
let afterReplace = sync(model, root)
check(afterReplace.errors.contains { $0.folder == 0 && $0.error == .notFound } && model.entries(id: 0) == nil, "depois da substituição, nada é listado da pasta nova")
model.close()
check(model.isClosed(), "projeto encerrado")

// --- Pasta ampla e orçamento ------------------------------------------------------------
let wide = base.appendingPathComponent("ampla")
for d in ["a", "b", "c"] { try! fm.createDirectory(at: wide.appendingPathComponent(d), withIntermediateDirectories: true) }
let wideRoot = try! ProjectRoot.open(path: bytes(wide))
_ = wideRoot.check()
let small = ProjectBudget(capacity: 2)
let broadModel = ProjectModel(broad: true, budget: small)
sync(broadModel, wideRoot)
let a = try! broadModel.expand(parent: 0, name: Data("a".utf8))
let b = try! broadModel.expand(parent: 0, name: Data("b".utf8))
check(broadModel.status(id: a).observation == .observed && broadModel.status(id: b).observation == .notObserved, "além do orçamento: não observada")
check(small.inUse() == 2, "orçamento em uso: raiz + 1")
check((try? broadModel.collapse(id: a)) == [a] && small.inUse() == 1, "recolher descarta e devolve ao orçamento")
let late = broadModel.takeRequests().map { wideRoot.list(request: $0) }
broadModel.close()
check(small.inUse() == 0, "encerrar devolve tudo ao orçamento")
check(broadModel.apply(listings: late).discarded == UInt64(late.count), "resultados atrasados descartados")
check(descriptorKqueueBudget(effectiveLimit: 256, reserve: 265) == 0 && descriptorKqueueBudget(effectiveLimit: 2048, reserve: 265) == 1024, "fórmula do orçamento (reserva como parâmetro)")
check(descriptorEffectiveLimit() > 0, "limite efetivo lido: \(descriptorEffectiveLimit())")

// --- Tempos -----------------------------------------------------------------------------------
let big = base.appendingPathComponent("grande")
try! fm.createDirectory(at: big, withIntermediateDirectories: true)
for i in 0..<10_000 { close(open(big.appendingPathComponent("arquivo-\(i).rs").path, O_CREAT | O_WRONLY, 0o644)) }
let bigRoot = try! ProjectRoot.open(path: bytes(big))
_ = bigRoot.check()
let bigModel = ProjectModel(broad: false, budget: budget)
var t = now()
let req = bigModel.takeRequests()[0]
let listing = DispatchQueue.global().sync { bigRoot.list(request: req) }
let tList = ms(t)
t = now()
let bigChanges = bigModel.apply(listings: [listing])
let tApply = ms(t)
t = now()
let packedEntries = bigModel.entries(id: 0)!
let decoded = unpackEntries(packedEntries)
let tEntries = ms(t)
check(decoded.count == 10_000 && unpackNames(bigChanges.folders[0].created).count == 10_000, "10 mil entradas atravessam empacotadas")
var events: [Data] = []
for i in 0..<5_000 {
    var p = bytes(i % 2 == 0 ? big : base.appendingPathComponent("outra")); p.append(contentsOf: Array("/arquivo-\(i).rs".utf8)); events.append(p)
}
let packedEvents = pack(events)
t = now()
let hits = try! bigModel.markDirtyPaths(rootPath: bytes(big), packedPaths: packedEvents)
let tEvents = ms(t)
check(hits == 2_500, "5 mil caminhos de evento: metade de fora descartada")
print(String(format: "TEMPOS | 10 mil entradas: listar (fundo) %.1f ms, aplicar %.1f ms, entradas empacotadas + decodificar no Swift %.1f ms (%d bytes) | 5 mil caminhos de evento: %.2f ms", tList, tApply, tEntries, packedEntries.count, tEvents))
bigModel.close()

print("\nProjeto (P2): \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
