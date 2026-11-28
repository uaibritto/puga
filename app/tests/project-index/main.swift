// Bloco 8, parte 2, E3 (ADR 0007): índice de caminhos no app.
//
// 1. Registro de vagas (seções 7.1 e 7.2), com operações sintéticas presas em semáforos:
//    vez garantida do índice com pressão contínua do explorador; contador zerado sem
//    pedido do índice; montagem travada com uma e com duas operações acima de 5 s.
// 2. Estados (Q11) num volume saudável: leitura do índice retida por um gancho além de
//    5 s (suspensão, "Tentar de novo" sem tentativa paralela, eventos registrados e
//    reconciliados antes de "disponível"), releitura incremental acima de 300 ms, pasta
//    ilegível, limite de entradas, pasta ampla sem percurso.
// 3. Medições com 10 mil e 100 mil arquivos: tempo até "disponível", memória, maior
//    pausa da thread principal e digitação (método do RB3) durante a construção.
// A leitura presa num volume que de fato não responde (SIGSTOP) está na bateria da P8.

import AppKit
import Darwin
import QuartzCore

ProjectDescriptorLimit.applyAtLaunch()
setvbuf(stdout, nil, _IOLBF, 0)
nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0
nonisolated(unsafe) var report: [String] = []
func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}
func measure(_ line: String) { report.append(line); print("     \(line)") }
@MainActor
func waitUntil(_ timeout: Double = 10, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    return cond()
}
@MainActor
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func touch(_ path: String) { close(open(path, O_CREAT | O_WRONLY, 0o644)) }
func hdiutil(_ args: [String]) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit(); return p.terminationStatus == 0
}
func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}
func pct(_ v: [Double], _ p: Double) -> Double {
    let s = v.sorted()
    return s.isEmpty ? 0 : s[min(s.count - 1, max(0, Int((p * Double(s.count)).rounded(.up)) - 1))] * 1000
}

let fm = FileManager.default
let tmp = NSTemporaryDirectory() + "orka-e3-\(getpid())"
try? fm.removeItem(atPath: tmp)
try! fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
let base = String(cString: realpath(tmp, nil)!)
defer { try? fm.removeItem(atPath: base) }
let home = Data(NSHomeDirectory().utf8)
let settings = ProjectObservationSettings(relistInterval: 0.05, rootCheckInterval: 0.3, rootCheckTimeout: 1.0)

// ═════ 1. Registro de vagas: vez garantida (7.1) e montagem travada (7.2) ═════
print("## 1. Vagas: prioridade do explorador, vez garantida e montagem travada")
final class Owner: @unchecked Sendable {}
final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}
final class Gates: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [String: DispatchSemaphore] = [:]
    func gate(_ label: String) -> DispatchSemaphore {
        lock.withLock {
            if let g = gates[label] { return g }
            let g = DispatchSemaphore(value: 0)
            gates[label] = g
            return g
        }
    }
    func open(_ label: String) { gate(label).signal() }
}
do {
    let reg = ProjectBlockingRegistry(limits: ProjectBlockingLimits(perMount: 2, global: 16, headroom: 0, checks: 2, operationDescriptors: 96, checkDescriptors: 16))
    let m = reg.mount(for: Data(base.utf8))
    let explorer = Owner(), indexOwner = Owner()
    let log = Log(), gates = Gates()
    func op(_ label: String, kind: ProjectBlockingKind, owner: AnyObject, cap: Int = .max) {
        _ = reg.submit(m, kind: kind, cost: 3, owner: owner, ownerCap: cap) { log.add(label); gates.gate(label).wait() }
    }
    // Só explorador: nada conta como preterição.
    op("e0", kind: .operation, owner: explorer); op("e1", kind: .operation, owner: explorer)
    op("e2", kind: .operation, owner: explorer)
    _ = waitUntil(1) { log.all.count == 2 }
    gates.open("e0"); _ = waitUntil(1) { log.all.count == 3 }
    check(reg.indexFairness.maxSkips == 0, "7.1: sem pedido do índice, nenhuma preterição contada")
    // Pressão contínua do explorador com um pedido do índice esperando.
    op("I", kind: .index, owner: indexOwner, cap: 1)
    for i in 3..<20 { op("e\(i)", kind: .operation, owner: explorer) }
    var released = ["e1", "e2"]
    var steps = 0
    while !log.all.contains("I") && steps < 20 {
        let next = released.removeFirst()
        let before = log.all.count
        gates.open(next)
        _ = waitUntil(1) { log.all.count > before }
        if let last = log.all.last, last != "I" { released.append(last) }
        steps += 1
    }
    let order = log.all
    let waitedFor = order.firstIndex(of: "I").map { $0 - order.firstIndex(of: "e3")! } ?? -1
    check(order.contains("I"), "7.1: com o explorador pedindo sem parar, o índice recebe a vaga (ordem: \(order.suffix(8)))")
    check(reg.indexFairness.maxSkips <= ProjectIndexFairness.maxSkips && waitedFor <= ProjectIndexFairness.maxSkips,
          "7.1: preterido no máximo \(ProjectIndexFairness.maxSkips) vezes seguidas (\(reg.indexFairness.maxSkips); vagas ao explorador antes: \(waitedFor))")
    // Libera tudo.
    for l in log.all { gates.open(l) }
    gates.open("I")
    for i in 0..<20 { gates.open("e\(i)") }
    _ = waitUntil(3) { reg.snapshot.operations == 0 }

    // Montagem travada (7.2): duas operações acima de 5 s; uma vaga livre.
    let reg2 = ProjectBlockingRegistry(limits: ProjectBlockingLimits(perMount: 3, global: 16, headroom: 0, checks: 2, operationDescriptors: 96, checkDescriptors: 16))
    let m2 = reg2.mount(for: Data(base.utf8))
    let log2 = Log(), gates2 = Gates()
    for l in ["A", "B"] { _ = reg2.submit(m2, kind: .operation, cost: 3, owner: explorer) { log2.add(l); gates2.gate(l).wait() } }
    _ = waitUntil(1) { log2.all.count == 2 }
    spin(ProjectIndexFairness.stalledAfter + 0.3)
    check(reg2.isStalled(m2), "7.2: operações acima de 5 s sem retorno: montagem travada")
    _ = reg2.submit(m2, kind: .index, cost: 3, owner: indexOwner, ownerCap: 1) { log2.add("I"); gates2.gate("I").wait() }
    spin(0.5)
    check(!log2.all.contains("I") && reg2.snapshot.operations == 2, "7.2: com uma vaga livre, nenhuma vaga de índice numa montagem travada")
    gates2.open("A")
    spin(0.5)
    check(!log2.all.contains("I"), "7.2: uma das duas presas voltou: a outra ainda passa de 5 s; o índice continua esperando")
    _ = reg2.submit(m2, kind: .operation, cost: 3, owner: explorer) { log2.add("E"); gates2.gate("E").wait() }
    check(waitUntil(1) { log2.all.contains("E") }, "7.2: o explorador segue as regras da P8 (recebe a vaga livre)")
    gates2.open("E")
    gates2.open("B")
    check(waitUntil(1) { log2.all.contains("I") }, "7.2: a última presa voltou: o índice volta a receber vaga")
    gates2.open("I")
    _ = waitUntil(2) { reg2.snapshot.operations == 0 }
}

// ═════ 2. Estados no app (volume saudável) ═════
print("\n## 2. Estados do índice (Q11)")
final class Hold: @unchecked Sendable {
    let lock = NSLock()
    var holding = false
    var delay = 0.0
    let gate = DispatchSemaphore(value: 0)
    func hook() {
        let (h, d) = lock.withLock { (holding, delay) }
        if d > 0 { Thread.sleep(forTimeInterval: d) }
        if h { gate.wait() }
    }
}

@MainActor
func openSession(_ path: String, indexLimit: UInt64? = nil) -> (ProjectSession, ProjectTree) {
    let s = ProjectSession(rootPath: Data(path.utf8), home: home, budget: ProjectDescriptorBudget(capacity: 64),
                           maxConcurrentListings: 8, observation: settings, indexLimit: indexLimit)
    let t = ProjectTree(session: s)
    check(waitUntil(10) { t.isOpen && t.root.listed }, "projeto aberto: \(path.split(separator: "/").last ?? "")")
    return (s, t)
}
@MainActor
func presented(_ s: ProjectSession) -> IndexStateKind? { s.indexStatusOffMain()?.presented }
@MainActor
func has(_ s: ProjectSession, _ p: String) -> Bool { s.indexPathsForTests().contains(Data(p.utf8)) }

let r2 = base + "/estados"
for d in ["a", "b", "c", "ign/x"] { try! fm.createDirectory(atPath: r2 + "/" + d, withIntermediateDirectories: true) }
for f in ["a/1.rs", "b/1.rs", "c/1.rs", "ign/x/2.rs"] { touch(r2 + "/" + f) }
try! "ign/\n".write(toFile: r2 + "/.gitignore", atomically: false, encoding: .utf8)
do {
    let (s, t) = openSession(r2)
    check(waitUntil(5) { presented(s) == .available }, "índice disponível ao abrir o projeto (em segundo plano)")
    check(has(s, "a/1.rs") && has(s, "b") && !has(s, "ign") && !has(s, "ign/x/2.rs"), "pastas e arquivos indexados; pasta excluída fora")
    check(s.indexPeakConcurrent == 1, "uma operação de índice por vez (pico \(s.indexPeakConcurrent))")
    // Releitura incremental acima de 300 ms: "construindo".
    let hold = Hold()
    s.setIndexListingHookForTests { hold.hook() }
    hold.lock.withLock { hold.delay = 0.7 }
    touch(r2 + "/c/2.rs")
    check(waitUntil(3) { presented(s) == .building }, "releitura incremental acima de 300 ms: \"construindo\" (regra 5)")
    check(waitUntil(3) { presented(s) == .available && has(s, "c/2.rs") }, "terminou: disponível, com o arquivo novo")
    hold.lock.withLock { hold.delay = 0 }
    // Leitura retida além de 5 s: suspensão; eventos registrados e reconciliados.
    hold.lock.withLock { hold.holding = true }
    touch(r2 + "/a/2.rs")
    check(waitUntil(3) { s.indexRunning }, "leitura do índice em andamento (retida)")
    let listingsBefore = s.indexListings
    check(waitUntil(7) { s.indexStatusOffMain()?.status.incomplete.first == .volumeNotResponding && presented(s) == .incomplete },
          "passados 5 s: incompleto, \"O volume não responde\" (7.2)")
    s.retryIndex()
    spin(0.3)
    check(s.indexListings == listingsBefore && s.indexPeakConcurrent == 1, "\"Tentar de novo\" com a leitura presa: nenhuma tentativa paralela")
    touch(r2 + "/b/novo.rs") // durante a suspensão: o evento é registrado
    spin(0.4)
    check(presented(s) == .incomplete, "durante a suspensão, os resultados não aparecem como atuais")
    hold.lock.withLock { hold.holding = false }
    hold.gate.signal()
    var firstAvailableHad: Bool?
    _ = waitUntil(5) {
        if presented(s) == .available { firstAvailableHad = has(s, "b/novo.rs") && has(s, "a/2.rs"); return true }
        return false
    }
    check(firstAvailableHad == true, "retorno: as mudanças da suspensão entram antes de \"disponível\" (7.2)")
    s.setIndexListingHookForTests(nil)
    // Pasta ilegível; "Tentar de novo".
    try! fm.createDirectory(atPath: r2 + "/trancada", withIntermediateDirectories: true)
    touch(r2 + "/trancada/x.rs")
    chmod(r2 + "/trancada", 0)
    check(waitUntil(3) { s.indexStatusOffMain()?.status.incomplete.contains(.unreadFolders) == true && presented(s) == .incomplete }, "pasta ilegível: incompleto")
    chmod(r2 + "/trancada", 0o755)
    s.retryIndex()
    check(waitUntil(3) { presented(s) == .available && has(s, "trancada/x.rs") }, "\"Tentar de novo\": disponível")
    t.close()
    spin(0.3)
    check(s.indexStatusOffMain() == nil, "fechar libera o índice")
}
do {
    let (s, t) = openSession(r2, indexLimit: 6)
    check(waitUntil(5) { presented(s) == .incomplete }, "limite de entradas: incompleto")
    let st = s.indexStatusOffMain()!.status
    check(st.incomplete.contains(.entryLimit) && st.entries <= 6, "limite conta pastas, arquivos e links (\(st.entries) de 6)")
    t.close()
}
let dmg = base + "/ampla.dmg", mnt = base + "/mnt"
try? fm.createDirectory(atPath: mnt, withIntermediateDirectories: true)
if hdiutil(["create", "-quiet", "-size", "8m", "-fs", "APFS", "-volname", "ORKAE3", dmg]) && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) {
    try! fm.createDirectory(atPath: mnt + "/p", withIntermediateDirectories: true)
    let (s, t) = openSession(mnt)
    spin(1.0)
    check(t.isBroad && presented(s) == .unavailable && s.indexStatusOffMain()?.status.unavailable == .broadRoot, "pasta ampla: índice indisponível")
    check(s.indexListings == 0, "pasta ampla: nenhuma listagem do índice (critério 10)")
    t.close()
    spin(0.2)
    _ = hdiutil(["detach", "-quiet", "-force", mnt])
} else {
    check(false, "imagem APFS para a pasta ampla")
}

// ═════ 3. Medições: 10 mil e 100 mil arquivos ═════
print("\n## 3. Medições")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
delegate.recoveryDirectory = URL(fileURLWithPath: base + "/Recovery")
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
delegate.presentAlert = { _ in }
delegate.noteRecent = { _ in }
for wc in delegate.controllers { wc.window?.close() }
spin(0.05)
let text = String(repeating: "fn exemplo() { let x = 1; }\n", count: 2_000)
try! Data(text.utf8).write(to: URL(fileURLWithPath: base + "/solto.rs"))

struct Typing { var keys: [Double] = []; var maxGap = 0.0 }
@MainActor
func type(in wc: DocumentWindowController, keys: Int, until: () -> Bool = { false }) -> Typing {
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    var r = Typing()
    var last = CACurrentMediaTime()
    let ticker = Timer(timeInterval: 0.001, repeats: true) { _ in
        MainActor.assumeIsolated { let now = CACurrentMediaTime(); r.maxGap = max(r.maxGap, now - last); last = now }
    }
    RunLoop.main.add(ticker, forMode: .common)
    var scheduled = CACurrentMediaTime() + 1.0 / 60
    for i in 0..<keys {
        if until() { break }
        let wait = scheduled - CACurrentMediaTime()
        if wait > 0 { RunLoop.main.run(until: Date().addingTimeInterval(wait)) }
        let t0 = CACurrentMediaTime()
        vp.insertText(String("abcdefghij "[String.Index(utf16Offset: i % 11, in: "abcdefghij ")]), replacementRange: NSRange(location: NSNotFound, length: 0))
        vp.displayIfNeeded()
        CATransaction.flush()
        r.keys.append(CACurrentMediaTime() - t0)
        scheduled = max(scheduled + 1.0 / 60, CACurrentMediaTime())
    }
    ticker.invalidate()
    return r
}

// Base A: documento solto, sem projeto.
let loose = delegate.open(url: URL(fileURLWithPath: base + "/solto.rs"))!
spin(0.3)
let baseline = type(in: loose, keys: 300)
loose.window?.close()
spin(0.2)
measure(String(format: "digitação sem projeto (A): p50 %.2f · p99 %.2f ms · maior pausa %.1f ms", pct(baseline.keys, 0.5), pct(baseline.keys, 0.99), baseline.maxGap * 1000))

for n in [10_000, 100_000] {
    let root = base + "/medida-\(n)"
    let perDir = 100
    for d in 0..<(n / perDir) {
        let dir = root + "/m\(d / 100)/d\(d)"
        try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for f in 0..<perDir { touch(dir + "/f\(f).rs") }
    }
    try! fm.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: URL(fileURLWithPath: root + "/src/main.rs"))
    try! fm.createDirectory(atPath: root + "/target", withIntermediateDirectories: true)
    for f in 0..<1000 { touch(root + "/target/o\(f).o") }
    try! "target/\n".write(toFile: root + "/.gitignore", atomically: false, encoding: .utf8)
    spin(1.0) // deixa passar os eventos da criação
    let mem0 = footprint()
    // Construção ao abrir: tempo até "disponível" (inclui abrir a janela e o editor).
    let t0 = CACurrentMediaTime()
    let pw = delegate.open(url: URL(fileURLWithPath: root))!
    let tree = pw.project!.tree
    _ = waitUntil(10) { tree.isOpen && tree.root.listed }
    let src = tree.root.children.first { $0.displayName == "src" }!
    pw.sidebar!.outline.expandItem(src)
    _ = waitUntil(5) { src.listed }
    let editor = delegate.openFromProject(src.children.first { $0.displayName == "main.rs" }!, in: pw)!
    let session = tree.session
    let ready = waitUntil(120) { presented(session) == .available }
    let elapsed = CACurrentMediaTime() - t0
    spin(0.3)
    let st = session.indexStatusOffMain()!.status
    let mem1 = footprint()
    check(ready && st.entries > UInt64(n), "\(n): índice disponível (\(st.entries) entradas, \(st.files) arquivos)")
    check(!session.indexPathsForTests().contains { $0.starts(with: Data("target".utf8)) }, "\(n): target/ (excluída) fora do índice")
    measure(String(format: "%d arquivos: disponível em %.2f s desde a abertura (janela e editor incluídos); %d entradas; %d listagens; memória do índice ≈ %.1f MB (estimativa do núcleo); pegada do processo +%.1f MB",
                   n, elapsed, st.entries, session.indexListings, Double(st.approximateBytes) / 1_048_576, Double(mem1 - mem0) / 1_048_576))
    // Reconstrução completa (perda de eventos): o mesmo trabalho da construção, com a
    // janela e o editor já abertos. Pausas da thread principal e digitação até terminar.
    for round in 1...2 {
        var maxGap = 0.0
        var last = CACurrentMediaTime()
        let ticker = Timer(timeInterval: 0.001, repeats: true) { _ in
            MainActor.assumeIsolated { let now = CACurrentMediaTime(); maxGap = max(maxGap, now - last); last = now }
        }
        RunLoop.main.add(ticker, forMode: .common)
        let listings0 = session.indexListings
        let r0 = CACurrentMediaTime()
        session.injectFSEventsForTests([ProjectFSEvent(path: Data(root.utf8), flags: UInt32(kFSEventStreamEventFlagUserDropped))])
        _ = waitUntil(2) { presented(session) == .building }
        let typing = type(in: editor, keys: 600) { presented(session) == .available }
        let rebuilt = waitUntil(120) { presented(session) == .available }
        let rebuildTime = CACurrentMediaTime() - r0
        ticker.invalidate()
        check(rebuilt && session.indexListings - listings0 >= n / perDir, "\(n), reconstrução \(round): percurso refeito (\(session.indexListings - listings0) listagens)")
        check(maxGap < 0.1, String(format: "\(n), reconstrução \(round): maior pausa da thread principal %.1f ms (< 100 ms)", maxGap * 1000))
        if typing.keys.count >= 5 {
            measure(String(format: "%d arquivos, reconstrução %d: %.2f s; digitação durante a construção: %d teclas; p50 %.2f · p99 %.2f ms; maior pausa %.1f ms",
                           n, round, rebuildTime, typing.keys.count, pct(typing.keys, 0.5), pct(typing.keys, 0.99), maxGap * 1000))
        } else {
            measure(String(format: "%d arquivos, reconstrução %d: %.2f s (rápida demais para amostra de digitação: %d teclas); maior pausa %.1f ms", n, round, rebuildTime, typing.keys.count, maxGap * 1000))
        }
    }
    for wc in delegate.controllers { wc.window?.close() }
    spin(0.5)
    try? fm.removeItem(atPath: root)
}

print("\n\(passes) ok, \(failures) falhas")
for line in report { print("MEDIDA \(line)") }
exit(failures == 0 ? 0 : 1)
