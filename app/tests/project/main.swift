// Bloco 8, P3: camada Swift fina do projeto (ProjectSession) sobre a fronteira, com o
// laço principal real. Confere: abertura fora da thread principal, entrega das mudanças
// na thread principal, limite de listagens simultâneas, thread principal sem pausas
// longas numa pasta grande, encerramento com listagens em andamento (nada entregue
// depois, orçamento devolvido), resultados obsoletos, raiz movida e substituída, erros
// tipados e lote de caminhos de evento. Sem interface (o explorador é etapa seguinte).

import AppKit
import Darwin

// P9: o limite flexível de descritores, como no lançamento do app (2.048, sem tocar no rígido).
ProjectDescriptorLimit.applyAtLaunch()

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

@MainActor
func waitUntil(_ timeout: Double = 15, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    return cond()
}

@MainActor
func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

func bytes(_ path: String) -> Data { Data(path.utf8) }

func readdirNames(_ path: String) -> Set<Data> {
    var out = Set<Data>()
    guard let d = opendir(path) else { return out }
    defer { closedir(d) }
    while let e = readdir(d) {
        var entry = e.pointee
        let len = Int(entry.d_namlen)
        let name = withUnsafeBytes(of: &entry.d_name) { Data($0.prefix(len)) }
        if name != Data(".".utf8) && name != Data("..".utf8) { out.insert(name) }
    }
    return out
}

func touch(_ path: String) { close(open(path, O_CREAT | O_WRONLY, 0o644)) }

let fm = FileManager.default
let tmp = NSTemporaryDirectory() + "orka-p3-\(getpid())"
try? fm.removeItem(atPath: tmp)
try! fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
let base = String(cString: realpath(tmp, nil)!) // caminho canônico (sem o link /var)
defer { try? fm.removeItem(atPath: base) }
let home = bytes(NSHomeDirectory())

/// Observa uma sessão: abertura e lotes entregues (sempre na thread principal).
@MainActor
final class Probe {
    var opened: Result<ProjectBroadKind?, ProjectOpenError>?
    var batches: [ProjectChangeSet] = []
    var roots: [ProjectRootState] = []
    var offMain = 0
    func attach(_ s: ProjectSession) {
        s.onOpened = { [unowned self] r in if !Thread.isMainThread { offMain += 1 }; opened = r }
        s.onChange = { [unowned self] c in if !Thread.isMainThread { offMain += 1 }; batches.append(c) }
        s.onRootState = { [unowned self] r in if !Thread.isMainThread { offMain += 1 }; roots.append(r) }
    }
}

@MainActor
func openSession(_ path: String, budget: ProjectDescriptorBudget = ProjectDescriptorBudget(capacity: 0), listings: Int = 4) -> (ProjectSession, Probe) {
    let s = ProjectSession(rootPath: bytes(path), home: home, budget: budget, maxConcurrentListings: listings)
    let p = Probe()
    p.attach(s)
    return (s, p)
}

// --- 1. Abertura e primeira listagem --------------------------------------------------------
let root1 = base + "/projeto"
try! fm.createDirectory(atPath: root1, withIntermediateDirectories: true)
// Pelos bytes exatos: o FileManager grava nomes passados como String em NFD (pela
// fileSystemRepresentation), o que esconderia a diferença entre NFC e NFD.
func makeDir(_ path: Data) { var p = path; p.append(0); _ = p.withUnsafeBytes { mkdir($0.bindMemory(to: CChar.self).baseAddress!, 0o755) } }
func makeFile(_ path: Data) { var p = path; p.append(0); _ = p.withUnsafeBytes { close(open($0.bindMemory(to: CChar.self).baseAddress!, O_CREAT | O_WRONLY, 0o644)) } }
for name in ["caf\u{e9}", "src", "docs"] { makeDir(bytes(root1 + "/") + Data(name.utf8)) }
for name in ["main.rs", "🦀.rs", "re\u{301}sume\u{301}.md"] { makeFile(bytes(root1 + "/") + Data(name.utf8)) }
touch(root1 + "/src/lib.rs")

let t0 = CACurrentMediaTime()
let (s1, p1) = openSession(root1)
let initCost = (CACurrentMediaTime() - t0) * 1000
check(initCost < 5, String(format: "criar a sessão não bloqueia a thread principal (%.2f ms)", initCost))
check((try? s1.expand(.root, name: Data("src".utf8))) == nil, "antes de abrir, nada é expandido (notOpen)")
check(waitUntil { p1.opened != nil && !p1.batches.isEmpty }, "abertura e primeira listagem entregues")
if case .success(let kind)? = p1.opened { check(kind == nil, "pasta comum (não ampla)") } else { check(false, "abertura") }
check(p1.batches.first?.folders.first?.firstListing == true, "primeiro lote: primeira listagem da raiz")
check(Set(s1.entries(.root)!.map(\.name)) == readdirNames(root1), "entradas com os bytes do readdir (NFC, NFD, emoji)")
check(s1.entries(.root)!.first { $0.name == Data("caf\u{e9}".utf8) }?.displayName == "caf\u{e9}", "nome exibido derivado dos bytes")

// --- 2. Erros tipados -------------------------------------------------------------------------
do { _ = try s1.expand(.root, name: Data("main.rs".utf8)); check(false, "arquivo expandido") } catch { check(error == .notExpandable, "arquivo não se expande (notExpandable)") }
do { _ = try s1.expand(ProjectFolderID(raw: 999), name: Data("x".utf8)); check(false, "pasta inexistente") } catch { check(error == .unknownFolder, "pasta inexistente (unknownFolder)") }
try! fm.createSymbolicLink(atPath: base + "/atalho", withDestinationPath: root1)
let (bad1, pb1) = openSession(base + "/atalho")
let (bad2, pb2) = openSession(base + "/nao-existe")
check(waitUntil { pb1.opened != nil && pb2.opened != nil }, "aberturas que falham também chegam à thread principal")
if case .failure(let e)? = pb1.opened { check(e == .notADirectory, "raiz por link recusada") } else { check(false, "raiz por link") }
if case .failure(let e)? = pb2.opened { check(e == .notFound, "raiz inexistente") } else { check(false, "raiz inexistente") }
bad1.close(); bad2.close()

// --- 3. Renomeação, lote de eventos e expansão preservada ----------------------------------
let src = try! s1.expand(.root, name: Data("src".utf8))
check(waitUntil { s1.state(src)?.listed == true }, "subpasta listada")
var before = p1.batches.count
try! fm.moveItem(atPath: root1 + "/src", toPath: root1 + "/codigo")
let marked = s1.markDirty(paths: [bytes(root1 + "/src"), bytes(root1 + "/codigo"), bytes("/fora/da/raiz")])
check(marked == 2, "lote de eventos: os dois caminhos de dentro marcam; o de fora é descartado")
check(waitUntil { p1.batches.count > before && s1.child(.root, name: Data("codigo".utf8)) == src }, "pasta renomeada: o mesmo nó, com o nome novo")
check(waitUntil { s1.state(src)?.verifying == false && s1.entries(src)?.map(\.name) == [Data("lib.rs".utf8)] }, "subpasta relida pelo caminho novo")

// --- 4. Limite de listagens simultâneas ---------------------------------------------------
let root2 = base + "/muitas"
for i in 0..<24 {
    try! fm.createDirectory(atPath: root2 + "/d\(i)", withIntermediateDirectories: true)
    for j in 0..<300 { touch(root2 + "/d\(i)/f\(j)") }
}
let (s2, p2) = openSession(root2, listings: 2)
check(waitUntil { !p2.batches.isEmpty }, "projeto com 24 pastas aberto")
let folders = (0..<24).map { try! s2.expand(.root, name: Data("d\($0)".utf8)) }
check(waitUntil { folders.allSatisfy { s2.state($0)?.listed == true } }, "24 pastas listadas")
check(s2.peakConcurrentListings <= 2, "no máximo 2 listagens simultâneas (pico \(s2.peakConcurrentListings))")
check(p2.offMain == 0 && p1.offMain == 0, "tudo entregue na thread principal")
s2.close()

// --- 5. Thread principal sem pausas longas numa pasta grande --------------------------------
let root3 = base + "/grande"
try! fm.createDirectory(atPath: root3 + "/pasta", withIntermediateDirectories: true)
for i in 0..<50_000 { touch(root3 + "/pasta/arquivo-\(i).rs") }
let (s3, p3) = openSession(root3)
check(waitUntil { !p3.batches.isEmpty }, "projeto grande aberto")
var lastTick = CACurrentMediaTime()
var maxGap = 0.0
let ticker = Timer(timeInterval: 0.001, repeats: true) { _ in
    MainActor.assumeIsolated {
        let now = CACurrentMediaTime()
        maxGap = max(maxGap, now - lastTick)
        lastTick = now
    }
}
RunLoop.main.add(ticker, forMode: .common)
let big = try! s3.expand(.root, name: Data("pasta".utf8))
check(waitUntil(30) { s3.state(big)?.listed == true }, "50 mil entradas listadas e aplicadas fora da thread principal")
ticker.invalidate()
let tEntries = CACurrentMediaTime()
let bigEntries = s3.entries(big)!
let entriesCost = (CACurrentMediaTime() - tEntries) * 1000
check(bigEntries.count == 50_000, "50 mil entradas na interface")
check(maxGap < 0.1, String(format: "maior pausa da thread principal durante a listagem e a aplicação: %.1f ms (limite do RB3: 100 ms)", maxGap * 1000))
print(String(format: "TEMPOS | 50 mil entradas: maior pausa da thread principal %.1f ms; entradas para a interface (na thread principal) %.1f ms", maxGap * 1000, entriesCost))
s3.close()

// --- 6. Encerramento com listagens em andamento (pasta ampla: raiz de volume) ---------------
let dmg = base + "/vol.dmg", mnt = base + "/mnt"
try! fm.createDirectory(atPath: mnt, withIntermediateDirectories: true)
func run(_ args: [String]) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit(); return p.terminationStatus == 0
}
if run(["create", "-quiet", "-size", "64m", "-fs", "APFS", "-volname", "ORKAP3", dmg]) && run(["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) {
    for i in 0..<12 {
        try! fm.createDirectory(atPath: mnt + "/d\(i)", withIntermediateDirectories: true)
        for j in 0..<5_000 { touch(mnt + "/d\(i)/f\(j)") }
    }
    let budget = ProjectDescriptorBudget(capacity: 8)
    let (s4, p4) = openSession(mnt, budget: budget, listings: 2)
    check(waitUntil { !p4.batches.isEmpty }, "raiz de volume aberta")
    if case .success(let kind)? = p4.opened { check(kind == .volumeRoot, "raiz de volume é ampla") } else { check(false, "raiz de volume") }
    let ids = (0..<12).map { try! s4.expand(.root, name: Data("d\($0)".utf8)) }
    let observed = ids.filter { s4.state($0)?.observation == .observed }.count
    check(observed == 7 && budget.inUse == 8, "orçamento de 8: raiz + 7 observadas, 5 sem observador")
    // Recolher com a listagem em andamento: o resultado é descartado pelo núcleo.
    try! s4.collapse(ids[11])
    check(s4.state(ids[11])?.known == false && budget.inUse == 8, "recolher a pasta sem observador não mexe no orçamento")
    try! s4.collapse(ids[0])
    check(budget.inUse == 7, "recolher devolve o observador")
    // Encerrar só quando houver listagens em execução ou na fila.
    let busy = waitUntil(5) { s4.listingsInFlight + s4.listingsQueued > 0 }
    let pendingAtClose = s4.listingsInFlight + s4.listingsQueued
    let delivered = s4.deliveredBatches
    s4.close()
    spin(1.5)
    check(busy && pendingAtClose > 0, "havia listagens em andamento ou na fila ao encerrar (\(pendingAtClose))")
    check(s4.deliveredBatches == delivered, "depois de encerrar, nada é entregue à interface")
    s4.drainWorkQueueForTests()
    spin(0.2)
    check(budget.inUse == 0, "encerrar devolve todo o orçamento")
    do { _ = try s4.expand(.root, name: Data("d1".utf8)); check(false, "expandir depois de encerrar") } catch { check(error == .closed, "depois de encerrar: closed") }
    _ = run(["detach", "-quiet", "-force", mnt])
} else {
    check(false, "imagem de disco para o teste de encerramento")
}

// --- 7. Raiz movida, perda de eventos e raiz substituída -----------------------------------
let moved = base + "/projeto-movido"
try! fm.moveItem(atPath: root1, toPath: moved)
s1.checkRoot()
check(waitUntil { !p1.roots.isEmpty }, "conferência da raiz entregue")
check(p1.roots.last == .found(path: bytes(moved), moved: true), "raiz movida: acompanhada pela identidade")
s1.signalLoss()
check(s1.isVerifyingAll, "perda: árvore inteira verificando")
check(waitUntil { !s1.isVerifyingAll }, "perda: tudo relido pelo descritor conferido")
check(Set(s1.entries(.root)!.map(\.name)) == readdirNames(moved), "entradas certas depois da movimentação")
try! fm.removeItem(atPath: moved)
try! fm.createDirectory(atPath: moved, withIntermediateDirectories: true)
touch(moved + "/INTRUSA")
p1.roots.removeAll()
s1.checkRoot()
check(waitUntil { !p1.roots.isEmpty } && p1.roots.last == .replaced(path: bytes(moved)), "pasta substituída: nunca aceita")
// T6: com a pasta substituída, o projeto deixa de listar até ser reaberto.
before = p1.batches.count
s1.markDirty(.root)
spin(0.5)
check(p1.batches.count == before, "depois da substituição, nenhuma releitura (o projeto deixa de listar)")
check(!(s1.entries(.root) ?? []).contains { $0.name == Data("INTRUSA".utf8) }, "nada da pasta nova é listado")
s1.close()
check(p1.offMain == 0, "nenhuma entrega fora da thread principal")

print("\nProjeto (P3): \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
