// Bloco 8, P4: adaptadores de observação (FSEvents nos projetos comuns, kqueue nas pastas
// amplas, descritor da raiz do A2) e conferência periódica da raiz, com o laço principal
// real e eventos reais do sistema. Eventos sintéticos (mesmo tratamento do FSEvents)
// cobrem perdas, duplicados, fora de ordem e marcadores enganosos. Sem interface.

import AppKit
import CoreServices
import Darwin

// P9: o limite flexível de descritores, como no lançamento do app (2.048, sem tocar no rígido).
ProjectDescriptorLimit.applyAtLaunch()

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

@MainActor
func waitUntil(_ timeout: Double = 10, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    return cond()
}

@MainActor
func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

func bytes(_ path: String) -> Data { Data(path.utf8) }
func touch(_ path: String) { close(open(path, O_CREAT | O_WRONLY, 0o644)) }
func openFDs() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }

func readdirNames(_ path: String) -> Set<Data> {
    var out = Set<Data>()
    guard let d = opendir(path) else { return out }
    defer { closedir(d) }
    while let e = readdir(d) {
        var entry = e.pointee
        let len = Int(entry.d_namlen)
        let name = withUnsafeBytes(of: &entry.d_name) { Data($0.prefix(len)) }
        if name != Data(".".utf8) && name != Data("..".utf8) && !name.starts(with: Data("._".utf8)) { out.insert(name) }
    }
    return out
}

func hdiutil(_ args: [String]) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit(); return p.terminationStatus == 0
}

let fm = FileManager.default
let tmp = NSTemporaryDirectory() + "orka-p4-\(getpid())"
try? fm.removeItem(atPath: tmp)
try! fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
let base = String(cString: realpath(tmp, nil)!)
defer { try? fm.removeItem(atPath: base) }
let home = bytes(NSHomeDirectory())
let settings = ProjectObservationSettings(relistInterval: 0.05, rootCheckInterval: 0.3, rootCheckTimeout: 1.0)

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
    let s = ProjectSession(rootPath: bytes(path), home: home, budget: budget, maxConcurrentListings: listings, observation: settings)
    let p = Probe()
    p.attach(s)
    check(waitUntil { p.opened != nil && !p.batches.isEmpty }, "aberto: \(path.split(separator: "/").last ?? "")")
    return (s, p)
}

@MainActor
func names(_ s: ProjectSession, _ f: ProjectFolderID) -> Set<Data> { Set((s.entries(f) ?? []).map(\.name)) }

let fdBaseline = openFDs()

// ============ Projeto comum: FSEvents ======================================================
let r1 = base + "/comum"
for d in ["a/sub/fundo", "b", "c/x/y"] { try! fm.createDirectory(atPath: r1 + "/" + d, withIntermediateDirectories: true) }
touch(r1 + "/arquivo.rs"); touch(r1 + "/salvo.rs"); touch(r1 + "/apagar.rs")
let (s1, p1) = openSession(r1)
let a = try! s1.expand(.root, name: Data("a".utf8))
let b = try! s1.expand(.root, name: Data("b".utf8))
check(waitUntil { s1.state(a)?.listed == true && s1.state(b)?.listed == true }, "pastas expandidas listadas")
let sub = try! s1.expand(a, name: Data("sub".utf8))
check(waitUntil { s1.state(sub)?.listed == true }, "subpasta listada")
spin(0.3)

// Criação percebida sem nenhuma marcação manual (critério 5: em até ~1 s).
var t = Date()
touch(r1 + "/a/novo.rs")
check(waitUntil(5) { names(s1, a).contains(Data("novo.rs".utf8)) }, "FSEvents: criação percebida")
let createLatency = Date().timeIntervalSince(t)
check(createLatency < 1.0, String(format: "criação refletida em %.0f ms (até ~1 s)", createLatency * 1000))

// Renomear, apagar e salvamento atômico na raiz.
try! fm.moveItem(atPath: r1 + "/arquivo.rs", toPath: r1 + "/renomeado.rs")
try! fm.removeItem(atPath: r1 + "/apagar.rs")
try! Data("novo".utf8).write(to: URL(fileURLWithPath: r1 + "/salvo.rs"), options: .atomic)
check(waitUntil(5) { names(s1, .root) == readdirNames(r1) }, "FSEvents: renomear, apagar e salvar atômico refletidos")
let allChanges = p1.batches.flatMap(\.folders).filter { $0.folder == .root }
check(allChanges.contains { $0.renamed.contains(ProjectRename(from: Data("arquivo.rs".utf8), to: Data("renomeado.rs".utf8))) }, "renomeação reconhecida pelo identificador")
check(allChanges.contains { $0.replaced.contains(Data("salvo.rs".utf8)) }, "salvamento atômico: substituição, não remoção")

// Mover uma pasta conhecida entre pastas conhecidas: o nó acompanha.
let fundo = try! s1.expand(sub, name: Data("fundo".utf8))
check(waitUntil { s1.state(fundo)?.listed == true }, "pasta funda listada")
try! fm.moveItem(atPath: r1 + "/a/sub", toPath: r1 + "/b/sub")
check(waitUntil(5) { s1.child(b, name: Data("sub".utf8)) == sub }, "FSEvents: pasta movida entre pastas conhecidas mantém o nó")
check(s1.child(sub, name: Data("fundo".utf8)) == fundo && s1.state(fundo)?.expanded == true, "a expansão abaixo acompanha")

// Mudança numa pasta não expandida: o caminho é descartado, nada é relido.
spin(0.5)
var rounds = s1.relistRounds, appliedBefore = s1.appliedResults, discardedBefore = s1.eventsDiscarded
touch(r1 + "/c/x/y/escondido.rs")
spin(1.0)
check(s1.eventsDiscarded > discardedBefore, "evento numa pasta não expandida descartado (\(s1.eventsDiscarded - discardedBefore))")
check(s1.appliedResults == appliedBefore, "nenhuma releitura por mudança fora das pastas conhecidas")

// Enxurrada: 5 mil arquivos numa pasta expandida.
var lastTick = ProcessInfo.processInfo.systemUptime, maxGap = 0.0
let ticker = Timer(timeInterval: 0.001, repeats: true) { _ in
    MainActor.assumeIsolated {
        let now = ProcessInfo.processInfo.systemUptime
        maxGap = max(maxGap, now - lastTick); lastTick = now
    }
}
RunLoop.main.add(ticker, forMode: .common)
rounds = s1.relistRounds
let fsBefore = s1.fseventsReceived
t = Date()
DispatchQueue.global().async { for i in 0..<5_000 { touch(r1 + "/b/enx-\(i).rs") } }
// Só a igualdade com o disco: depois de uma enxurrada, a atividade de metadados do
// sistema nos arquivos novos (indexação) gera eventos por alguns segundos e a pasta é
// relida de novo, agrupada (os marcadores não servem para descartar eventos, T4).
check(waitUntil(20) { names(s1, b) == readdirNames(r1 + "/b") && readdirNames(r1 + "/b").count == 5_001 }, "enxurrada de 5 mil arquivos: modelo igual ao disco")
let stormTime = Date().timeIntervalSince(t)
ticker.invalidate()
let stormEvents = s1.fseventsReceived - fsBefore, stormRounds = s1.relistRounds - rounds
check(stormRounds < stormEvents / 20, "releituras agrupadas: \(stormRounds) rodadas para \(stormEvents) eventos")
check(maxGap < 0.1, String(format: "maior pausa da thread principal na enxurrada: %.1f ms", maxGap * 1000))
print(String(format: "MEDIDA | enxurrada 5 mil: %d eventos, %d rodadas de releitura, modelo igual ao disco em %.2f s, maior pausa %.1f ms", stormEvents, stormRounds, stormTime, maxGap * 1000))
let afterRounds = s1.relistRounds, afterEvents = s1.fseventsReceived
spin(3)
print("MEDIDA | 3 s depois da enxurrada: \(s1.fseventsReceived - afterEvents) eventos de metadados, \(s1.relistRounds - afterRounds) rodadas de releitura")
check(names(s1, b) == readdirNames(r1 + "/b"), "modelo continua igual ao disco depois da atividade de metadados")

// Eventos sintéticos: duplicados, fora de ordem, marcadores enganosos, perdas.
touch(r1 + "/a/sintetico.rs")
let removedFlag = UInt32(kFSEventStreamEventFlagItemRemoved) // marcador errado: o arquivo existe
s1.injectFSEventsForTests([ProjectFSEvent(path: bytes(r1 + "/a/sintetico.rs"), flags: removedFlag),
                           ProjectFSEvent(path: bytes(r1 + "/a/sintetico.rs"), flags: removedFlag),
                           ProjectFSEvent(path: bytes("/outro/lugar/x"), flags: 0)])
check(waitUntil(5) { names(s1, a).contains(Data("sintetico.rs".utf8)) }, "marcador enganoso (\"removido\") e duplicado: a releitura decide")
try! fm.removeItem(atPath: r1 + "/a/sintetico.rs")
touch(r1 + "/b/perdido.rs")
let lossFlag = UInt32(kFSEventStreamEventFlagUserDropped)
s1.injectFSEventsForTests([ProjectFSEvent(path: bytes(r1), flags: lossFlag)])
check(waitUntil(5) { names(s1, a) == readdirNames(r1 + "/a") && names(s1, b) == readdirNames(r1 + "/b") && !s1.isVerifyingAll }, "perda: tudo o que é conhecido relido")
touch(r1 + "/b/sub/fundo/scan.rs")
s1.injectFSEventsForTests([ProjectFSEvent(path: bytes(r1 + "/b/sub"), flags: UInt32(kFSEventStreamEventFlagMustScanSubDirs))])
check(waitUntil(5) { names(s1, fundo).contains(Data("scan.rs".utf8)) }, "MustScanSubDirs: subárvore conhecida relida")

// Raiz movida: RootChanged + conferência; o fluxo é refeito no caminho novo.
let r1m = base + "/comum-movido"
p1.roots.removeAll()
try! fm.moveItem(atPath: r1, toPath: r1m)
check(waitUntil(5) { p1.roots.contains(.found(path: bytes(r1m), moved: true)) }, "raiz movida: percebida e acompanhada pela identidade")
spin(0.3)
touch(r1m + "/a/depois.rs")
check(waitUntil(5) { names(s1, a).contains(Data("depois.rs".utf8)) }, "observação continua no caminho novo")

// Raiz apagada depois de movida (o FSEvents não avisa): a conferência periódica acha.
p1.roots.removeAll()
try! fm.removeItem(atPath: r1m)
check(waitUntil(5) { p1.roots.contains { if case .notFound = $0 { true } else { false } } }, "raiz apagada: \"Pasta não encontrada\" pela conferência")
check(p1.offMain == 0, "projeto comum: tudo entregue na thread principal")
s1.close()

// ============ Substituição e volume que não responde ======================================
let r2 = base + "/substituida"
try! fm.createDirectory(atPath: r2 + "/d", withIntermediateDirectories: true)
let (s2, p2) = openSession(r2)
try! fm.removeItem(atPath: r2)
try! fm.createDirectory(atPath: r2, withIntermediateDirectories: true)
touch(r2 + "/INTRUSA")
check(waitUntil(5) { p2.roots.contains(.replaced(path: bytes(r2))) }, "pasta substituída: nunca aceita")
spin(0.5)
check(!names(s2, .root).contains(Data("INTRUSA".utf8)), "nada da pasta nova é listado")
s2.close()

let r3 = base + "/sem-resposta"
try! fm.createDirectory(atPath: r3 + "/d", withIntermediateDirectories: true)
let (s3, p3) = openSession(r3)
final class Gate: @unchecked Sendable { let sem = DispatchSemaphore(value: 0); var blocking = true }
let gate = Gate()
s3.setRootCheckHookForTests { if gate.blocking { gate.sem.wait() } }
spin(0.6) // a batida periódica começa uma conferência, que fica presa
check(s3.isRootCheckPending, "conferência presa (volume simulado sem resposta)")
let started = s3.rootChecksStarted
check(!s3.checkRoot(), "com uma conferência pendente, outra não começa (\"Tentar de novo\" indisponível)")
check(waitUntil(3) { p3.roots.contains(.notResponding) }, "passado o tempo limite: \"O volume não responde\"")
check(s3.isVerifyingAll, "árvore não é apresentada como atual (verificando)")
check(s3.entries(.root) != nil, "o modelo não é apagado")
rounds = s3.relistRounds
s3.markDirty(.root)
spin(0.5)
check(s3.relistRounds == rounds, "sem novas listagens enquanto não responde")
check(s3.rootChecksStarted == started, "no máximo uma conferência pendente")
gate.blocking = false
gate.sem.signal()
check(waitUntil(5) { p3.roots.last.map { if case .found = $0 { true } else { false } } ?? false }, "a raiz volta a responder")
check(waitUntil(5) { !s3.isVerifyingAll }, "tudo relido depois de voltar")
s3.close()

// ============ Pasta ampla: kqueue numa raiz de volume ======================================
let dmg = base + "/vol.dmg", mnt = base + "/mnt"
try! fm.createDirectory(atPath: mnt, withIntermediateDirectories: true)
if hdiutil(["create", "-quiet", "-size", "64m", "-fs", "APFS", "-volname", "ORKAP4", dmg]) && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) {
    for i in 0..<6 { try! fm.createDirectory(atPath: mnt + "/d\(i)/fundo", withIntermediateDirectories: true) }
    let fdBeforeBroad = openFDs()
    let budget = ProjectDescriptorBudget(capacity: 3)
    let (s4, p4) = openSession(mnt, budget: budget)
    if case .success(let kind)? = p4.opened { check(kind == .volumeRoot, "raiz de volume: pasta ampla") }
    let d0 = try! s4.expand(.root, name: Data("d0".utf8))
    let d1 = try! s4.expand(.root, name: Data("d1".utf8))
    let d2 = try! s4.expand(.root, name: Data("d2".utf8))
    check(waitUntil { [d0, d1, d2].allSatisfy { s4.state($0)?.listed == true } && s4.kqueueWatchers == 2 }, "orçamento 3: raiz + 2 pastas com descritor")
    check(s4.state(d2)?.observation == .notObserved, "terceira pasta: não observada, sem descritor")
    check(openFDs() - fdBeforeBroad == 4, "descritores: o da raiz do A2 (também o observador kqueue da raiz, contado 1 vez no orçamento) + a pasta conferida (base das listagens) + 2 pastas (\(openFDs() - fdBeforeBroad))")
    spin(0.3)
    touch(mnt + "/d0/novo.rs")
    check(waitUntil(5) { names(s4, d0).contains(Data("novo.rs".utf8)) }, "kqueue: criação numa pasta observada")
    touch(mnt + "/raiz.rs")
    check(waitUntil(5) { names(s4, .root).contains(Data("raiz.rs".utf8)) }, "kqueue no descritor da raiz (A2): criação na raiz")
    spin(0.3)
    appliedBefore = s4.appliedResults
    touch(mnt + "/d5/fundo/escondido.rs")
    touch(mnt + "/d2/sem-observador.rs")
    spin(1.0)
    check(s4.appliedResults == appliedBefore, "pastas não observadas: nenhum aviso, nenhuma leitura")
    check(!names(s4, d2).contains(Data("sem-observador.rs".utf8)), "pasta não observada fica como estava (possivelmente desatualizada)")
    try! s4.collapse(d0)
    check(waitUntil { s4.kqueueWatchers == 1 } && budget.inUse == 2, "recolher fecha o descritor e devolve ao orçamento")
    try! s4.refresh(d2)
    check(waitUntil { s4.state(d2)?.observation == .observed && s4.kqueueWatchers == 2 }, "Atualizar com descritor livre: passa a ser observada")
    check(names(s4, d2).contains(Data("sem-observador.rs".utf8)), "Atualizar relê a pasta")
    try! fm.moveItem(atPath: mnt + "/d1", toPath: mnt + "/d1-renomeada")
    check(waitUntil(5) { s4.child(.root, name: Data("d1-renomeada".utf8)) == d1 }, "kqueue: pasta observada renomeada, mesmo nó")
    touch(mnt + "/d1-renomeada/depois.rs")
    check(waitUntil(5) { names(s4, d1).contains(Data("depois.rs".utf8)) }, "o descritor acompanha a pasta renomeada")

    // Esgotamento de descritores: listagem com erro (nunca vazia) e observador devolvido.
    var held: [Int32] = []
    while true { let fd = open("/dev/null", O_RDONLY); if fd < 0 { break }; held.append(fd) }
    let d3 = try! s4.expand(.root, name: Data("d3".utf8))
    check(waitUntil(5) { s4.state(d3)?.error != nil }, "sem descritores: a listagem dá erro (\(String(describing: s4.state(d3)?.error)))")
    check(s4.state(d3)?.listed == false, "sem descritores: nunca uma lista vazia")
    for fd in held { close(fd) }
    try! s4.refresh(d3)
    check(waitUntil(5) { s4.state(d3)?.listed == true && s4.state(d3)?.error == nil }, "descritores de volta: Atualizar lista a pasta")

    // Ejeção com tudo observado: não pode ser impedida.
    p4.roots.removeAll()
    let ejected = hdiutil(["detach", "-quiet", mnt])
    check(ejected, "ejetar sem forçar com o projeto aberto e observado")
    check(waitUntil(5) { p4.roots.contains(.volumeGone) }, "volume ejetado: \"Volume indisponível\"")
    check(waitUntil(3) { s4.kqueueWatchers == 0 }, "descritores das pastas fechados")
    check(s4.entries(.root) != nil, "o modelo não é apagado (desconexão não é exclusão)")
    // Volume de volta: readoção pela identidade e observação refeita.
    _ = hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg])
    check(waitUntil(5) { p4.roots.last.map { if case .found = $0 { true } else { false } } ?? false }, "volume remontado: raiz readotada pela identidade")
    check(waitUntil(5) { s4.kqueueWatchers >= 1 && !s4.isVerifyingAll }, "observação refeita e tudo relido")
    touch(mnt + "/d2/apos-remontar.rs")
    check(waitUntil(5) { names(s4, d2).contains(Data("apos-remontar.rs".utf8)) }, "observação funcionando depois de remontar")
    s4.close()
    s4.drainWorkQueueForTests()
    spin(0.5)
    check(budget.inUse == 0, "encerrar devolve todo o orçamento")
    check(p4.offMain == 0, "pasta ampla: tudo entregue na thread principal")
    _ = hdiutil(["detach", "-quiet", "-force", mnt])
} else {
    check(false, "imagem de disco para a pasta ampla")
}

// ============ Encerramento ================================================================
spin(0.5)
let fdEnd = openFDs()
check(fdEnd <= fdBaseline + 1, "descritores de volta ao início depois de encerrar tudo (início \(fdBaseline), fim \(fdEnd))")

print("\nObservação (P4): \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
