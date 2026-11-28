// Bloco 8, P9: limite de descritores no app aberto pelo Finder (ADR 0006, seção 6.2).
// Roda o lançamento real do app (AppDelegate, com a elevação experimental se a variável
// ORKA_DESCRIPTOR_SOFT_LIMIT estiver definida) e usa o orçamento real (reserva provisória de
// 265). Cenários: limites e orçamento; pasta ampla e pasta comum; volume parado (vagas da
// P8); remontagem; falta de descritores. Código de medição, descartável.

import AppKit
import Darwin

setvbuf(stdout, nil, _IOLBF, 0)
nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}
func note(_ s: String) { print("     \(s)") }

@MainActor
func waitUntil(_ timeout: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    return cond()
}
@MainActor
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

func run(_ path: String, _ args: [String], timeout: Double = 60) -> Int32? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try? p.run()
    let end = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < end { usleep(10_000) }
    return p.isRunning ? nil : p.terminationStatus
}
func openFDs() -> Int { (0..<16384).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }
func helperPids() -> Set<Int32> {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-u", String(getuid()), "diskimages-helper"]
    let pipe = Pipe()
    p.standardOutput = pipe
    try? p.run(); p.waitUntilExit()
    return Set(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int32($0) })
}

let base = String(cString: realpath(NSTemporaryDirectory(), nil)!) + "/orka-p9-\(getpid())"
try? FileManager.default.removeItem(atPath: base)
try! FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)

// Lançamento real do app.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
delegate.recoveryDirectory = URL(fileURLWithPath: base + "/Recovery")
delegate.presentAlert = { _ in }
delegate.noteRecent = { _ in }
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
spin(0.5)

// ═════ 1. Limites e orçamento ═════
print("## 1. Limites e orçamento")
let rec = ProjectDescriptorLimit.record!
func hardText(_ h: UInt64) -> String { h == UInt64(Int64.max) ? "ilimitado" : String(h) }
note("limite recebido: flexível \(rec.receivedSoft), rígido \(hardText(rec.receivedHard))")
note("pedido no lançamento: \(rec.requested); resultado: \(rec.outcome)")
note("limite em uso: flexível \(rec.finalSoft), rígido \(hardText(rec.finalHard))")
check(rec.finalHard == rec.receivedHard, "o limite rígido não mudou")
let expectRaise = rec.receivedHard >= rec.requested
check(expectRaise ? (rec.outcome == .raised && rec.finalSoft == rec.requested) : (rec.outcome == .hardLimitTooLow && rec.finalSoft == rec.receivedSoft),
      expectRaise ? "elevado para \(rec.requested) no lançamento" : "rígido menor que o pedido: não tentado; segue com o recebido (\(rec.finalSoft))")
let effective = descriptorEffectiveLimit()
let reserve = ProjectExplorerProvisional.descriptorReserve
let capacity = delegate.projectBudget.capacity
note("limite efetivo \(effective) (kern.maxfilesperproc incluído); reserva \(reserve); orçamento do kqueue \(capacity)")
check(effective == min(rec.finalSoft, 10240) && capacity == descriptorKqueueBudget(effectiveLimit: effective, reserve: reserve), "orçamento calculado sobre o limite efetivo real")
let atLaunch = openFDs()
note("descritores abertos depois do lançamento (janela, recuperação etc.): \(atLaunch)")
let blocking = ProjectExplorerProvisional.blocking
let worst = blocking.operationDescriptors + blocking.checkDescriptors
note("pior caso das vagas da P8: \(worst) temporários; folga de \(Int(effective) - atLaunch - worst - Int(capacity)) descritores com o orçamento do kqueue inteiro ocupado")

func limitNow(_ moment: String) { let c = ProjectDescriptorLimit.current(); note("limite flexível agora (\(moment)): \(c.soft)") }
limitNow("depois do lançamento")
// ═════ 2. Pasta ampla (imagem APFS) e pasta comum ═════
print("\n## 2. Pasta ampla e pasta comum")
let dmg = base + "/ampla.dmg", mnt = base + "/ampla"
try! FileManager.default.createDirectory(atPath: mnt, withIntermediateDirectories: true)
_ = run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "32m", "-fs", "APFS", "-volname", "P9AMPLA", dmg])
var before = helperPids()
_ = run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg])
for d in 1...60 {
    try! FileManager.default.createDirectory(atPath: "\(mnt)/d\(d)", withIntermediateDirectories: true)
    for f in 1...5 { close(open("\(mnt)/d\(d)/f\(f)", O_CREAT | O_WRONLY, 0o644)) }
}
_ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt])
before = helperPids()
_ = run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg])
var helper = helperPids().subtracting(before).first ?? 0

limitNow("antes de abrir o primeiro projeto")
let wa = delegate.open(url: URL(fileURLWithPath: mnt))!
let ta = wa.project!.tree
check(waitUntil(10) { ta.isOpen && ta.root.listed }, "pasta ampla aberta (raiz do volume)")
check(ta.isBroad, "classificada como ampla")
limitNow("projeto amplo aberto")
let expandCount = 40
for d in 1...expandCount {
    if let n = ta.root.children.first(where: { $0.displayName == "d\(d)" }) { wa.sidebar!.outline.expandItem(n) }
}
_ = waitUntil(10) { (1...expandCount).allSatisfy { d in ta.root.children.first { $0.displayName == "d\(d)" }?.listed == true } }
spin(1.0)
let nodes = (1...expandCount).compactMap { d in ta.root.children.first { $0.displayName == "d\(d)" } }
let observed = nodes.filter { $0.state?.observation == .observed }.count
let stale = nodes.filter { $0.status == .possiblyStale }.count
note("\(expandCount) pastas expandidas: \(observed) observadas por kqueue, \(stale) \"Possivelmente desatualizada\"; observadores \(ta.session.kqueueWatchers); orçamento em uso \(delegate.projectBudget.inUse) de \(capacity)")
check(nodes.count == expandCount && nodes.allSatisfy(\.listed), "as \(expandCount) pastas listadas")
check(UInt64(observed) == min(UInt64(expandCount), capacity > 0 ? capacity - 1 : 0) || capacity == 0 && observed == 0,
      "observadas = o que o orçamento permite (\(observed))")
touch: do {
    close(open("\(mnt)/d1/novo.txt", O_CREAT | O_WRONLY, 0o644))
    let d1 = nodes[0]
    let seen = waitUntil(3) { d1.children.contains { $0.displayName == "novo.txt" } }
    note("mudança numa pasta expandida (d1): \(seen ? "aparece sozinha (kqueue)" : "não aparece sem \"Atualizar\"")")
    if capacity == 0 { check(!seen && d1.status == .possiblyStale, "sem orçamento: sem observação, \"Possivelmente desatualizada\"") }
    else { check(seen, "com orçamento: a mudança aparece sozinha") }
}
let fdBroad = openFDs()
note("descritores com a pasta ampla aberta e \(expandCount) pastas expandidas: \(fdBroad) (+\(fdBroad - atLaunch))")

let common = base + "/comum"
for d in 1...10 { try! FileManager.default.createDirectory(atPath: "\(common)/c\(d)", withIntermediateDirectories: true) }
let wc = delegate.open(url: URL(fileURLWithPath: common))!
let tc = wc.project!.tree
check(waitUntil(10) { tc.isOpen && tc.root.listed }, "pasta comum aberta")
limitNow("projeto comum aberto (FSEvents)")
for n in tc.root.children { wc.sidebar!.outline.expandItem(n) }
_ = waitUntil(5) { tc.root.children.allSatisfy(\.listed) }
close(open("\(common)/c3/novo.txt", O_CREAT | O_WRONLY, 0o644))
let c3 = tc.root.children.first { $0.displayName == "c3" }!
check(waitUntil(3) { c3.children.contains { $0.displayName == "novo.txt" } }, "pasta comum: mudança aparece sozinha (FSEvents)")
note("descritores com as duas pastas abertas: \(openFDs()) (+\(openFDs() - atLaunch))")

// ═════ 3. Volume parado (vagas da P8) ═════
print("\n## 3. Volume parado")
// Cache frio: fecha, monta de novo e reabre antes de parar (o índice do volume lido com as
// primeiras pastas deixaria as outras em cache).
wa.window?.close()
spin(0.5)
_ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt])
before = helperPids()
_ = run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg])
helper = helperPids().subtracting(before).first ?? 0
let ws = delegate.open(url: URL(fileURLWithPath: mnt))!
let ts = ws.project!.tree
_ = waitUntil(10) { ts.isOpen && ts.root.listed }
let fdBeforeStop = openFDs()
kill(helper, SIGSTOP)
let reg = ProjectBlockingRegistry.shared
for d in 1...60 {
    if let n = ts.root.children.first(where: { $0.displayName == "d\(d)" }) { ws.sidebar!.outline.expandItem(n) }
}
spin(3.0)
let snap = reg.snapshot
let fdStuck = openFDs()
note("com o volume parado e 60 pastas pedidas: \(snap.operations) vagas de operação em uso, \(snap.operationDescriptors) descritores reservados; descritores abertos \(fdStuck) (+\(fdStuck - fdBeforeStop)) de \(rec.finalSoft)")
check(snap.operations > 0, "há chamadas realmente presas (\(snap.operations))")
check(fdStuck < Int(rec.finalSoft), "abaixo do limite flexível com chamadas presas")
// Abrir um documento com o volume parado (outro volume): os documentos continuam abrindo.
let doc = base + "/doc.txt"
try! Data("texto\n".utf8).write(to: URL(fileURLWithPath: doc))
let wd = delegate.open(url: URL(fileURLWithPath: doc))
check(wd?.filePath != nil, "documento de outro volume abre com o volume parado")
wd?.window?.close()
kill(helper, SIGCONT)
check(waitUntil(5) { reg.snapshot.operations == 0 }, "volume de volta: vagas livres")

// ═════ 4. Remontagem ═════
print("\n## 4. Remontagem")
ws.window?.close()
spin(0.5)
_ = run("/usr/bin/hdiutil", ["detach", "-quiet", mnt])
before = helperPids()
_ = run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg])
helper = helperPids().subtracting(before).first ?? 0
let wa2 = delegate.open(url: URL(fileURLWithPath: mnt))!
let ta2 = wa2.project!.tree
check(waitUntil(10) { ta2.isOpen && ta2.root.listed }, "remontado: projeto reaberto e listado")
check(delegate.projectBudget.inUse <= capacity, "orçamento consistente depois de reabrir (\(delegate.projectBudget.inUse) de \(capacity))")

// ═════ 5. Falta de descritores ═════
print("\n## 5. Falta de descritores")
limitNow("antes de ocupar")
// Ocupa descritores até restarem 2 livres no limite flexível (outro uso do app esgotou
// quase tudo): menos que uma listagem precisa (3).
let freeTarget = 2
var hogs: [Int32] = []
while openFDs() < Int(rec.finalSoft) - freeTarget {
    let fd = open("/dev/null", O_RDONLY)
    if fd < 0 { break }
    hogs.append(fd)
}
note("ocupados \(hogs.count) descritores; livres \(Int(rec.finalSoft) - openFDs())")
func probeEMFILE() -> String {
    var got: [Int32] = []
    var err: Int32 = 0
    for _ in 0..<5 {
        let fd = open("/dev/null", O_RDONLY)
        if fd < 0 { err = errno; break }
        got.append(fd)
    }
    for fd in got { close(fd) }
    return "\(got.count) aberturas antes de \(err == 0 ? "nenhum erro" : String(cString: strerror(err)))"
}
note("sonda antes de expandir: \(probeEMFILE())")
for d in 1...30 {
    if let n = ta2.root.children.first(where: { $0.displayName == "d\(d)" }) { wa2.sidebar!.outline.expandItem(n) }
}
spin(3.0)
note("sonda depois de expandir: \(probeEMFILE()); descritores abertos \(openFDs()), maior número \((0..<16384).last { fcntl(Int32($0), F_GETFD) != -1 } ?? -1)")
let n2 = (1...30).compactMap { d in ta2.root.children.first { $0.displayName == "d\(d)" } }
let listed = n2.filter(\.listed).count
let errored = n2.filter { $0.state?.error != nil }.count
let emptyWrong = n2.filter { $0.listed && $0.children.isEmpty }.count
note("30 pastas expandidas com \(freeTarget) descritores livres: \(listed) listadas, \(errored) com erro (\(Set(n2.compactMap { $0.state?.error }.map { "\($0)" }).sorted().joined(separator: ", "))), \(n2.filter { $0.state?.observation == .notObserved }.count) sem observação; observadores abertos \(ta2.session.kqueueWatchers)")
check(emptyWrong == 0, "nenhuma pasta aparece vazia por falta de descritor (RB6)")
check(listed + errored == 30 || listed == 30, "toda pasta termina listada ou com erro")
// Um documento ainda abre e salva?
let w3 = delegate.open(url: URL(fileURLWithPath: doc))
let docOK = w3?.filePath != nil
note("abrir documento com \(freeTarget) descritores livres: \(docOK ? "abre" : "não abre (\(delegate.controllers.isEmpty ? "" : "aviso de erro"))")")
w3?.window?.close()
for fd in hogs { close(fd) }
spin(0.5)
let refreshed = n2.filter { $0.state?.error != nil || !$0.listed }
for n in refreshed { ta2.refresh(n) }
check(waitUntil(5) { n2.allSatisfy(\.listed) }, "descritores de volta: \"Atualizar\" lista as pastas")

// ═════ Fim ═════
for wc in delegate.controllers { wc.window?.close() }
spin(1.0)
check(delegate.projects.isEmpty && delegate.projectBudget.inUse == 0, "projetos encerrados; orçamento em 0")
note("descritores no fim: \(openFDs()) (no lançamento: \(atLaunch))")
_ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt])
try? FileManager.default.removeItem(atPath: base)
print("\n\(passes) ok, \(failures) falhas")
exit(failures == 0 ? 0 : 1)
