// Bloco 8, P8: chamadas presas num volume que de fato não responde (critérios G1–G8 e
// T1–T7 da proposta aprovada; investigação em docs/benchmarks/bloco-8-p7-listagens-presas.md).
//
// O volume deixa de responder como na P7: imagens de disco (hdiutil, -nobrowse, sem sudo)
// servidas pelo `diskimages-helper` do próprio usuário, suspenso por SIGSTOP. Nada é
// simulado no Puga, exceto a conferência presa do G5 (gancho de teste, como na P4).
// Usa a sessão, a árvore e o registro de vagas reais, com os limites provisórios do app.

import AppKit
import Darwin

// P9: o limite flexível de descritores, como no lançamento do app (2.048, sem tocar no rígido).
ProjectDescriptorLimit.applyAtLaunch()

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

func openFDs() -> Int { (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }

/// Threads das vagas (pelo nome): operações e conferências presas ou em andamento.
func slotThreads() -> (operations: Int, checks: Int) {
    var list: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return (-1, -1) }
    var ops = 0, checks = 0
    for i in 0..<Int(count) {
        var info = thread_extended_info()
        var n = mach_msg_type_number_t(MemoryLayout<thread_extended_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { thread_info(list[i], thread_flavor_t(THREAD_EXTENDED_INFO), $0, &n) }
        }
        if kr == KERN_SUCCESS {
            let name = withUnsafeBytes(of: &info.pth_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            if name == "dev.orka.projeto.operacao" { ops += 1 }
            if name == "dev.orka.projeto.conferencia" { checks += 1 }
        }
        mach_port_deallocate(mach_task_self_, list[i])
    }
    vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
    return (ops, checks)
}

func helperPids() -> Set<Int32> {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-u", String(getuid()), "diskimages-helper"]
    let pipe = Pipe()
    p.standardOutput = pipe
    try? p.run(); p.waitUntilExit()
    return Set(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int32($0) })
}

let base = String(cString: realpath(NSTemporaryDirectory(), nil)!) + "/orka-p8-\(getpid())"
try? FileManager.default.removeItem(atPath: base)
try! FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
let registry = ProjectBlockingRegistry.shared
let settings = ProjectObservationSettings(relistInterval: 0.05, rootCheckInterval: 0.3, rootCheckTimeout: 1.0)
let home = Data(NSHomeDirectory().utf8)

/// Uma imagem de disco: pastas fora do cache a cada montagem nova.
final class Volume: @unchecked Sendable {
    let name: String
    let dmg: String
    let mnt: String
    var helper: Int32 = 0
    var stopped = false

    init(_ name: String, fs: String = "APFS", folders: Int = 40) {
        self.name = name
        dmg = "\(base)/\(name).dmg"
        mnt = "\(base)/\(name)"
        try! FileManager.default.createDirectory(atPath: mnt, withIntermediateDirectories: true)
        precondition(run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "16m", "-fs", fs, "-volname", name, dmg]) == 0, "imagem \(name)")
        attach()
        for d in 1...folders {
            for top in ["", "p/"] {
                try! FileManager.default.createDirectory(atPath: "\(mnt)/\(top)d\(d)", withIntermediateDirectories: true)
                for f in 1...5 { close(open("\(mnt)/\(top)d\(d)/f\(f)", O_CREAT | O_WRONLY, 0o644)) }
            }
        }
        remount()
    }

    func attach() {
        let before = helperPids()
        precondition(run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) == 0, "attach \(name)")
        helper = helperPids().subtracting(before).first ?? 0
        precondition(helper != 0, "processo da imagem \(name)")
    }

    /// Monta de novo (cache frio).
    func remount() {
        resume()
        _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
        attach()
    }

    func stop() { kill(helper, SIGSTOP); stopped = true }
    func resume() { if stopped { kill(helper, SIGCONT); stopped = false } }
    func killHelper() { kill(helper, SIGKILL); stopped = false }
    func detach() { resume(); _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30) }
}

@MainActor
final class Project {
    let session: ProjectSession
    let tree: ProjectTree
    var roots: [ProjectRootState] = []
    var ids: [Int: ProjectFolderID] = [:]

    /// `listed`: espera a raiz listada (falso quando as vagas da montagem estão todas presas:
    /// a listagem da raiz espera vaga, como projetado).
    /// `indexLimit`: as seções da P8 precisam de pastas fora do cache para as listagens do
    /// explorador ficarem presas; o índice (E3), que começa ao abrir o projeto, leria todas
    /// e as deixaria no cache. Nelas, o índice existe mas para na raiz (limite 1). A seção
    /// I usa o índice completo (`nil`).
    init(_ path: String, listings: Int = ProjectExplorerProvisional.maxConcurrentListings, listed: Bool = true, indexLimit: UInt64? = 1) {
        session = ProjectSession(rootPath: Data(path.utf8), home: home, budget: ProjectDescriptorBudget(capacity: 64),
                                 maxConcurrentListings: listings, observation: settings, indexLimit: indexLimit)
        tree = ProjectTree(session: session)
        let probe = session.onRootState
        session.onRootState = { [unowned self] s in roots.append(s); probe?(s) }
        if !waitUntil(15, { tree.isOpen && (!listed || tree.root.listed) }) { check(false, "abertura de \(path)") }
    }

    @discardableResult
    func expand(_ range: ClosedRange<Int>) -> [ProjectFolderID] {
        range.map { d in
            let id = try! session.expand(.root, name: Data("d\(d)".utf8))
            ids[d] = id
            if let n = tree.root.children.first(where: { $0.displayName == "d\(d)" }) { tree.expand(n) }
            return id
        }
    }

    func close() { tree.close() }
}

func mountInfo(_ v: Volume) -> (operations: Int, waiting: Int, checks: Int, waitingChecks: Int)? {
    let point = Data(v.mnt.utf8)
    return registry.snapshot.mounts.last { $0.point == point && !$0.sealed }.map { ($0.operations, $0.waiting, $0.checks, $0.waitingChecks) }
}

let limits = ProjectExplorerProvisional.blocking
/// Seção única (reprodução): ORKA_STUCK_ONLY=G1 | G2 | G3 | G5 | T3 | T7; ORKA_STUCK_REPEAT=n
/// repete a seção n vezes.
let only = ProcessInfo.processInfo.environment["ORKA_STUCK_ONLY"]
let repeats = Int(ProcessInfo.processInfo.environment["ORKA_STUCK_REPEAT"] ?? "") ?? 1
func section(_ name: String) -> Bool { only == nil || only == name }
print("Limites (provisórios): \(limits.perMount) por montagem, \(limits.global) no total, folga \(limits.headroom), \(limits.checks) conferências, descritores \(limits.operationDescriptors) + \(limits.checkDescriptors)\n")

// ═════ G1, T1, T2, T5, T6: um volume parado ═════
print("## G1, T1, T2, T5, T6: um volume parado")
let v1 = Volume("P8A")
if section("G1") {
    let p = Project(v1.mnt + "/p")
    spin(0.5)
    let fd0 = openFDs(), th0 = slotThreads()
    v1.stop()
    p.expand(1...40)
    _ = waitUntil(5) { (mountInfo(v1)?.operations ?? 0) >= limits.perMount }
    spin(1.0)
    let m = mountInfo(v1)
    let th = slotThreads()
    check(m?.operations == limits.perMount, "G1: vagas em uso na montagem = \(m?.operations ?? -1) (esperado \(limits.perMount))")
    check((m?.waiting ?? 0) > 0, "G1: as demais esperam vaga (\(m?.waiting ?? 0))")
    check(th.operations - th0.operations <= limits.perMount && th.checks - th0.checks <= 1, "G1: threads das vagas: \(th.operations - th0.operations) de operação, \(th.checks - th0.checks) de conferência (≤ \(limits.perMount) + 1)")
    check(openFDs() - fd0 <= limits.perMount * 3 + 2, "G1: descritores a mais = \(openFDs() - fd0) (≤ \(limits.perMount * 3 + 2))")
    // Estados na interface (T5): esperando vaga e, depois de 5 s, aviso neutro; nunca C4.
    let waitingNode = p.tree.root.children.first { n in n.folder.map { p.session.phaseOffMain($0) }.map { if case .waiting = $0 { true } else { false } } ?? false }
    check(waitUntil(2) { waitingNode?.status == .waitingSlot }, "T5: pasta sem vaga: \"Aguardando outras leituras deste volume\"")
    check(waitUntil(7) { p.tree.header == .someFoldersSlow }, "T5: leituras presas além de 5 s: aviso neutro no cabeçalho")
    check(!p.roots.contains(.notResponding) && !p.tree.header.treeIsStale, "T5: a raiz responde (cache): nunca \"O volume não responde\"")
    let running = p.tree.root.children.first { n in n.folder.map { p.session.phaseOffMain($0) }.map { if case .running = $0 { true } else { false } } ?? false }
    if let running { check(running.status == .slow && !p.tree.canRefresh(running), "T2: pasta presa: \"Demorando…\" e \"Atualizar\" desabilitado") }
    // T2: "Atualizar" e avisos numa pasta pendente não geram pedido nem descritor.
    let pendingFolders = (1...40).compactMap { p.ids[$0] }.filter { p.session.phaseOffMain($0) != nil }
    let before = (p.session.listingsInFlight, p.session.listingsQueued, openFDs(), slotThreads().operations)
    for _ in 1...20 { for f in pendingFolders { try? p.session.refresh(f); p.session.markDirty(f) } }
    spin(1.0)
    let after = (p.session.listingsInFlight, p.session.listingsQueued, openFDs(), slotThreads().operations)
    note("antes: \(before.0) em execução, \(before.1) esperando, \(before.2) descritores, \(before.3) threads; depois: \(after.0), \(after.1), \(after.2), \(after.3)")
    check(after.0 == before.0 && after.1 == before.1 && after.3 == before.3 && after.2 <= before.2 + 1,
          "T2: 20× Atualizar e avisos em pastas pendentes: pedidos, threads e descritores inalterados")
    // T1/G6: fechar e reabrir 3× com o volume parado; números constantes no tempo.
    p.close()
    for _ in 1...3 {
        let q = Project(v1.mnt + "/p", listed: false)
        check(waitUntil(2) { q.tree.root.phase.map { if case .waiting = $0 { true } else { false } } ?? false } || q.tree.root.listed,
              "T1: reaberto com as vagas da montagem presas: a raiz espera vaga (sem thread nova)")
        if q.tree.root.listed { q.expand(1...40) }
        spin(0.5)
        q.close()
    }
    spin(1.0)
    let a = (slotThreads(), openFDs())
    spin(8.0)
    let b = (slotThreads(), openFDs())
    check(a.0.operations - th0.operations <= limits.perMount && b.0.operations == a.0.operations && b.1 == a.1,
          "T1: fechar e reabrir 3× parado: threads \(a.0.operations - th0.operations) → \(b.0.operations - th0.operations), descritores +\(a.1 - fd0) → +\(b.1 - fd0) (constantes, ≤ vagas)")
    // T6: o volume volta; um projeto aberto lista tudo, completo, e a base volta.
    v1.resume()
    let r = Project(v1.mnt + "/p")
    let t0 = Date()
    r.expand(1...40)
    let all = waitUntil(5) { (1...40).allSatisfy { r.session.state(r.ids[$0]!)?.listed == true } }
    check(all && (1...40).allSatisfy { r.session.state(r.ids[$0]!)?.entryCount == 5 }, String(format: "T6: volume de volta: 40 pastas completas em %.0f ms", Date().timeIntervalSince(t0) * 1000))
    r.close()
    _ = waitUntil(5) { registry.snapshot.operations == 0 && slotThreads().operations == th0.operations }
    spin(0.5)
    check(registry.snapshot.operations == 0 && slotThreads().operations <= th0.operations, "T6: vagas e threads de volta a zero")
    check(openFDs() <= fd0 + 1, "T6: descritores de volta à base (\(fd0) → \(openFDs()))")
}

// ═════ G2: quatro volumes parados e um saudável ═════
print("\n## G2: distribuição entre volumes")
let others = (1...4).map { Volume("P8\(["B", "C", "D", "E"][$0 - 1])") }
let healthy = Volume("P8OK", folders: 10)
if section("G2") {
    let vols = [v1] + Array(others.prefix(3)) // A, B, C, D
    for v in vols { v.remount() }
    healthy.remount()
    let projects = vols.map { Project($0.mnt + "/p") }
    let pe = Project(healthy.mnt + "/p")
    spin(0.5)
    registry.resetInstrumentationForTests()
    for v in vols { v.stop() }
    for (i, p) in projects.enumerated() {
        p.expand(1...(i < 3 ? 40 : 10))
        _ = waitUntil(3) { (mountInfo(vols[i])?.operations ?? 0) >= (i < 3 ? limits.perMount : 1) }
    }
    spin(1.0)
    let dist = vols.map { mountInfo($0)?.operations ?? -1 }
    let t0 = Date()
    pe.expand(1...10)
    let ok = waitUntil(3) { (1...10).allSatisfy { pe.session.state(pe.ids[$0]!)?.listed == true } }
    let healthyTime = Date().timeIntervalSince(t0)
    let snap = registry.snapshot
    note("distribuição A/B/C/D: \(dist.map(String.init).joined(separator: "/")); pico global \(snap.peakOperations)")
    check(dist == [8, 8, 8, 1], "G2: distribuição 8/8/8/1 (obtida \(dist.map(String.init).joined(separator: "/")))")
    check(ok && healthyTime < 1, String(format: "G2: o volume saudável lista as 10 pastas em %.0f ms (< 1 s), sem esperar os parados", healthyTime * 1000))
    check(snap.peakOperations <= 26, "G2: uso global nunca passou de 26 (pico \(snap.peakOperations))")
    check(snap.maxLockHoldCPU < 0.001, String(format: "G8: trabalho sob a trava do registro no máximo %.3f ms de CPU (< 1 ms; relógio %.3f ms)", snap.maxLockHoldCPU * 1000, snap.maxLockHold * 1000))
    for p in projects + [pe] { p.close() }
    for v in vols { v.resume() }
    _ = waitUntil(10) { registry.snapshot.operations == 0 }
}

// ═════ G3, G4, G6: doze volumes parados ═════
print("\n## G3, G4, G6: doze volumes parados")
let more = (1...7).map { Volume("P8F\($0)", folders: 12) }
let twelve = [v1] + others + more // 1 + 4 + 7 = 12
if section("G3") {
    for v in twelve { v.remount() }
    let projects = twelve.map { Project($0.mnt + "/p") }
    spin(0.5)
    let fd0 = openFDs(), th0 = slotThreads()
    registry.resetInstrumentationForTests()
    // Pausa da thread principal durante tudo.
    var last = ProcessInfo.processInfo.systemUptime, maxGap = 0.0
    let ticker = Timer(timeInterval: 0.001, repeats: true) { _ in
        MainActor.assumeIsolated {
            let now = ProcessInfo.processInfo.systemUptime
            maxGap = max(maxGap, now - last); last = now
        }
    }
    RunLoop.main.add(ticker, forMode: .common)
    for v in twelve { v.stop() }
    for p in projects { p.expand(1...12) }
    spin(3.0)
    let snap = registry.snapshot
    let perMount = twelve.map { mountInfo($0)?.operations ?? 0 }
    note("vagas por montagem: \(perMount.map(String.init).joined(separator: " ")); total \(snap.operations)")
    check(snap.operations <= limits.global && snap.peakOperations <= limits.global, "G3: uso global ≤ \(limits.global) (agora \(snap.operations), pico \(snap.peakOperations))")
    check(perMount.allSatisfy { $0 <= limits.perMount }, "G3: nenhuma montagem passa de \(limits.perMount)")
    let starved = perMount.filter { $0 == 0 }.count
    check(starved == 0 || snap.operations >= limits.global, "G3: montagem sem vaga só com o teto global esgotado (\(starved) sem vaga)")
    // G4: com as vagas de operação presas, as conferências continuam.
    let checks0 = projects.map(\.session.rootChecksStarted)
    spin(1.5)
    let advanced = zip(projects, checks0).filter { $0.0.session.rootChecksStarted > $0.1 }.count
    check(advanced == projects.count, "G4: conferências continuam em todos os \(projects.count) projetos com as vagas de operação presas (\(advanced))")
    // G6: recursos limitados e constantes, mesmo com Atualizar e reaberturas.
    for p in projects { for d in 1...12 { try? p.session.refresh(p.ids[d]!) } }
    let reopened = (0..<3).map { _ in Project(twelve[0].mnt + "/p", listed: false) }
    spin(1.0)
    let a = (slotThreads(), openFDs()) // depois das reaberturas (cada projeto aberto tem os 2 descritores da raiz)
    for p in projects { for d in 1...12 { try? p.session.refresh(p.ids[d]!) } }
    spin(6.0)
    let b = (slotThreads(), openFDs())
    let threadsOps = b.0.operations - th0.operations, threadsChecks = b.0.checks - th0.checks
    check(threadsOps <= limits.global && threadsChecks <= limits.checks, "G6: threads das vagas: \(threadsOps) de operação (≤ \(limits.global)), \(threadsChecks) de conferência (≤ \(limits.checks))")
    check(b.1 - fd0 <= limits.operationDescriptors + limits.checkDescriptors, "G6: descritores a mais = \(b.1 - fd0) (≤ \(limits.operationDescriptors + limits.checkDescriptors))")
    check(b.0.operations == a.0.operations && abs(b.1 - a.1) <= 2, "G6: constantes com Atualizar e 3 reaberturas (threads \(a.0.operations) → \(b.0.operations), descritores \(a.1) → \(b.1))")
    check(maxGap < 0.1, String(format: "G3: maior pausa da thread principal %.1f ms (< 100 ms)", maxGap * 1000))
    let held = registry.snapshot
    check(held.maxLockHoldCPU < 0.001, String(format: "G8: trabalho sob a trava do registro no máximo %.3f ms de CPU (relógio %.3f ms)", held.maxLockHoldCPU * 1000, held.maxLockHold * 1000))
    ticker.invalidate()
    for q in reopened { q.close() }
    for p in projects { p.close() }
    for v in twelve { v.resume() }
    _ = waitUntil(15) { registry.snapshot.operations == 0 }
    check(registry.snapshot.operations == 0 && registry.snapshot.checks == 0, "volumes de volta: nenhuma vaga ocupada")
}

// ═════ G5, T4: conferências presas (gancho) em 9 volumes ═════
print("\n## G5, T4: nove conferências presas")
for round in stride(from: 1, through: section("G5") ? repeats : 0, by: 1) {
    if repeats > 1 { note("rodada \(round) de \(repeats)") }
    let nine = Array(twelve.prefix(9))
    for v in nine { v.remount() }
    let projects = nine.map { Project($0.mnt + "/p") }
    final class Gate: @unchecked Sendable { var held = true }
    let gates = projects.map { _ in Gate() }
    for (p, g) in zip(projects, gates) { p.session.setRootCheckHookForTests { while g.held { usleep(5000) } } }
    // A batida de cada sessão tem o próprio ritmo: qual projeto fica sem vaga é visto pelo
    // estado. Uma conferência iniciada antes dos ganchos ainda pode terminar e liberar a vaga
    // (P9: era a corrida do G5); por isso a escolha só é feita quando as 8 em execução estão
    // comprovadamente presas (já viraram C4) e uma espera vaga.
    let t0 = Date()
    let settled = waitUntil(8) {
        registry.snapshot.checks == limits.checks
            && projects.filter({ $0.roots.contains(.notResponding) }).count == limits.checks
            && projects.contains { $0.session.blockingSummaryOffMain(slowAfter: 5).checkWaiting }
    }
    let waitingIndex = projects.firstIndex { $0.session.blockingSummaryOffMain(slowAfter: 5).checkWaiting } ?? 8
    func diag(_ why: String) {
        let snap = registry.snapshot
        note("DIAG \(why); esperando: \(waitingIndex); conferências em uso \(snap.checks)")
        for (i, p) in projects.enumerated() {
            let m = snap.mounts.last { $0.point == Data(nine[i].mnt.utf8) }
            note("DIAG projeto \(i): pendente \(p.session.isRootCheckPending), esperando \(p.session.blockingSummaryOffMain(slowAfter: 5).checkWaiting), conferências \(p.session.rootChecksStarted), cabeçalho \(p.tree.header), estados \(p.roots.suffix(3)); montagem \(m.map { "\($0.serial) lacrada \($0.sealed) em uso \($0.checks) esperando \($0.waitingChecks)" } ?? "nenhuma")")
        }
    }
    if !projects.contains(where: { $0.session.blockingSummaryOffMain(slowAfter: 5).checkWaiting }) {
        let snap = registry.snapshot
        note("DIAG nenhuma conferência esperando vaga; conferências em uso \(snap.checks)")
        for (i, p) in projects.enumerated() {
            note("DIAG projeto \(i): pendente \(p.session.isRootCheckPending), esperando \(p.session.blockingSummaryOffMain(slowAfter: 5).checkWaiting), conferências \(p.session.rootChecksStarted), estados \(p.roots.suffix(3))")
        }
        for m in snap.mounts where nine.contains(where: { Data($0.mnt.utf8) == m.point }) {
            note("DIAG montagem \(m.serial) \(String(decoding: m.point, as: UTF8.self).split(separator: "/").last ?? ""): lacrada \(m.sealed), conferências \(m.checks), esperando \(m.waitingChecks)")
        }
    }
    let runningProjects = projects.indices.filter { $0 != waitingIndex }.map { projects[$0] }
    check(registry.snapshot.checks == limits.checks, "G5: 8 conferências em execução (vagas de conferência esgotadas)")
    let c4 = settled && runningProjects.allSatisfy { $0.roots.contains(.notResponding) }
    if !c4 { diag("C4 faltando") }
    check(c4, String(format: "G5: as 8 conferências em execução viram \"O volume não responde\" (%.1f s; tempo limite 1 s + batida)", Date().timeIntervalSince(t0)))
    let ninth = projects[waitingIndex]
    let shown = waitUntil(2) { ninth.tree.header == .waitingCheck }
    if !shown { diag("aviso de espera faltando") }
    check(shown, "G5: a 9ª espera vaga: \"Aguardando para verificar este volume\"")
    spin(3.0) // 3 × o tempo limite
    check(!ninth.roots.contains(.notResponding) && ninth.tree.header == .waitingCheck, "G5: depois de 3 × o tempo limite esperando vaga, a 9ª não é C4")
    // Uma das 8 responde: a 9ª ganha a vaga, começa e só então conta o tempo limite.
    let firstRunning = projects.indices.first { $0 != waitingIndex }!
    gates[firstRunning].held = false
    let started = waitUntil(3) { (mountInfo(nine[waitingIndex])?.checks ?? 0) == 1 }
    let t1 = Date()
    check(started, "G5: a 9ª ganha a vaga quando uma das 8 termina")
    check(waitUntil(1) { ninth.tree.header == .verifying }, "G5: em execução depois da espera: \"Verificando…\" (300 ms contados do início da execução)")
    check(waitUntil(4) { ninth.roots.contains(.notResponding) }, String(format: "T4: a 9ª, presa em execução, vira C4 depois do tempo limite dela (%.1f s)", Date().timeIntervalSince(t1)))
    for g in gates { g.held = false }
    for p in projects { p.session.setRootCheckHookForTests(nil); p.close() }
    _ = waitUntil(10) { registry.snapshot.checks == 0 }
}

// ═════ T3: pasta ampla com abertura kqueue presa ═════
print("\n## T3: pasta ampla, abertura kqueue presa")
if section("T3") {
    let v = v1
    v.remount()
    let p = Project(v.mnt) // raiz do volume: pasta ampla
    check(p.tree.isBroad, "T3: raiz do volume é pasta ampla")
    p.expand(40...40) // listada e observada antes de parar
    _ = waitUntil(5) { p.session.state(p.ids[40]!)?.listed == true && p.session.kqueueWatchers >= 1 }
    v.stop()
    p.expand(1...3) // listagens e aberturas kqueue presas
    spin(1.0)
    let checks0 = p.session.rootChecksStarted
    let batches0 = p.session.deliveredBatches
    p.session.markDirty(p.ids[40]!) // pasta em cache: releitura numa vaga livre
    let t0 = Date()
    _ = try? p.session.collapse(p.ids[3]!)
    let collapseTime = Date().timeIntervalSince(t0)
    let delivered = waitUntil(3) { p.session.deliveredBatches > batches0 }
    spin(1.0)
    check(collapseTime < 0.05, String(format: "T3: recolher responde com a abertura kqueue presa (%.1f ms)", collapseTime * 1000))
    check(delivered, "T3: a fila de trabalho continua: releitura de outra pasta entregue")
    check(p.session.rootChecksStarted > checks0, "T3: as conferências continuam (\(p.session.rootChecksStarted - checks0) novas)")
    p.close()
    v.resume()
    _ = waitUntil(10) { registry.snapshot.operations == 0 }
}

// ═════ T7R: a raiz quando o volume morre (pasta ampla) ═════
// O volume morre com o projeto aberto na raiz dele: a raiz é "Volume indisponível", nunca
// "A pasta foi substituída" (o caminho passa a cair no ponto de montagem vazio, noutro
// volume, e o aviso REVOKE pode chegar depois da conferência). Reprodução: ORKA_STUCK_ONLY=T7R.
print("\n## T7R: raiz com o volume morto (pasta ampla)")
var replacedRounds = 0, goneRounds = 0, roundsRun = 0
for round in stride(from: 1, through: section("T7R") ? max(repeats, 6) : 0, by: 1) {
    let v = v1
    v.remount()
    let p = Project(v.mnt)
    spin(0.3)
    p.roots.removeAll()
    // Rodadas pares: como na P7, o volume para com listagens e aberturas kqueue presas antes
    // de morrer.
    if round % 2 == 0 {
        v.stop()
        p.expand(1...12)
        spin(1.0)
    }
    v.killHelper()
    _ = waitUntil(5) { p.roots.contains(where: { if case .found = $0 { false } else { true } }) }
    spin(1.0) // conferências seguintes
    let replaced = p.roots.contains { if case .replaced = $0 { true } else { false } }
    let gone = p.roots.contains(.volumeGone)
    roundsRun += 1
    if replaced { replacedRounds += 1 }
    if gone && !replaced { goneRounds += 1 }
    note("rodada \(round): \(p.roots.map { "\($0)" }.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }.joined(separator: " → "))")
    p.close()
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", v.mnt], timeout: 30)
    v.attach()
}
if roundsRun > 0 {
    check(replacedRounds == 0 && goneRounds == roundsRun, "T7R: volume morto: raiz \"Volume indisponível\" em \(goneRounds) de \(roundsRun) rodadas; \"substituída\" em \(replacedRounds)")
}

// ═════ T7, G7: o volume morre com chamadas presas; remontagem ═════
print("\n## T7, G7: volume morto e remontagem")
for (label, rootSuffix) in section("T7") ? [("comum", "/p"), ("ampla", "")] : [] {
    let v = v1
    v.remount()
    let p = Project(v.mnt + rootSuffix)
    spin(0.3)
    let oldMount = registry.snapshot.mounts.last { $0.point == Data(v.mnt.utf8) && !$0.sealed }?.serial
    v.stop()
    p.expand(1...20)
    spin(1.0)
    v.killHelper()
    let ended = waitUntil(10) { (1...20).allSatisfy { d in
        guard let st = p.session.state(p.ids[d]!) else { return true }
        return st.error != nil || st.listed
    } }
    let errors = (1...20).compactMap { p.session.state(p.ids[$0]!)?.error }
    note("erros (\(label)): " + Dictionary(grouping: errors, by: { "\($0)" }).map { "\($0.value.count)× \($0.key)" }.sorted().joined(separator: ", "))
    let partial = (1...20).filter { p.session.state(p.ids[$0]!)?.listed == true && p.session.state(p.ids[$0]!)?.entryCount != 5 }.count
    check(ended, "T7 (\(label)): toda pasta pendente termina (nenhuma carregando sem fim)")
    check(errors.allSatisfy { $0 == .volumeUnavailable } && partial == 0, "T7 (\(label)): erros \"Volume indisponível\" (\(errors.count)); nenhuma leitura parcial aceita")
    _ = waitUntil(10) { registry.snapshot.operations == 0 }
    let sealedGone = !registry.snapshot.mounts.contains { $0.serial == oldMount && !$0.sealed }
    check(sealedGone, "G7 (\(label)): a entrada da montagem antiga foi lacrada")
    p.close()
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", v.mnt], timeout: 30)
    v.attach()
    let q = Project(v.mnt + rootSuffix)
    let newMount = registry.snapshot.mounts.last { $0.point == Data(v.mnt.utf8) && !$0.sealed }?.serial
    check(newMount != nil && newMount != oldMount, "G7 (\(label)): a montagem nova recebe entrada nova (\(oldMount ?? 0) → \(newMount ?? 0))")
    q.expand(1...10)
    check(waitUntil(5) { (1...10).allSatisfy { q.session.state(q.ids[$0]!)?.listed == true } }, "G7 (\(label)): a montagem nova lista normalmente")
    q.close()
}
if section("T7") { // exFAT: sem UUID estável
    let x = Volume("P8X", fs: "ExFAT", folders: 10)
    let p = Project(x.mnt + "/p")
    let first = registry.snapshot.mounts.last { $0.point == Data(x.mnt.utf8) && !$0.sealed }?.serial
    x.stop()
    p.expand(1...10)
    spin(1.0)
    let stuck = mountInfo(x)?.operations ?? 0
    x.killHelper()
    _ = waitUntil(10) { registry.snapshot.operations == 0 }
    p.close()
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", x.mnt], timeout: 30)
    x.attach()
    let q = Project(x.mnt + "/p")
    let second = registry.snapshot.mounts.last { $0.point == Data(x.mnt.utf8) && !$0.sealed }
    check(second != nil && second!.serial != first && second!.operations == 0, "G7 (exFAT): remontagem com entrada nova e sem herdar contagem (\(stuck) presas antes)")
    q.close()
    x.detach()
}

// ═════ I: índice com o volume parado (ADR 0007, seção 7.2) ═════
print("\n## I: índice com o volume parado")
@MainActor
func indexState(_ p: Project) -> IndexStateKind? { p.session.indexStatusOffMain()?.presented }
@MainActor
func indexNotResponding(_ p: Project) -> Bool { p.session.indexStatusOffMain()?.status.incomplete.first == .volumeNotResponding }
/// Um pouco de espera antes de cada listagem do índice: o percurso ainda está andando
/// quando o volume para (a chamada presa é real: SIGSTOP).
let slowIndex: @Sendable () -> Void = { Thread.sleep(forTimeInterval: 0.05) }
if section("I") {
    let vi = Volume("P8I")
    // I1: leitura do índice presa: suspensão, vaga e descritores seguros, explorador com o
    // resto das vagas, retomada sozinha até "disponível".
    var p = Project(vi.mnt + "/p", listed: false, indexLimit: nil)
    p.session.setIndexListingHookForTests(slowIndex)
    _ = waitUntil(10) { p.tree.root.listed }
    vi.stop()
    check(waitUntil(9) { indexNotResponding(p) && indexState(p) == .incomplete }, "I1: leitura do índice presa: depois de 5 s, incompleto, \"O volume não responde\"")
    check(p.session.indexRunning && (mountInfo(vi)?.operations ?? 0) >= 1 && registry.snapshot.operationDescriptors >= ProjectBlockingCost.listing,
          "I1: a vaga e os descritores da leitura presa continuam ocupados")
    let listingsStuck = p.session.indexListings
    p.session.retryIndex()
    spin(0.5)
    check(p.session.indexListings == listingsStuck && p.session.indexPeakConcurrent == 1, "I1: \"Tentar de novo\" com a leitura presa: nenhuma tentativa paralela")
    p.expand(1...40)
    check(waitUntil(5) { (mountInfo(vi)?.operations ?? 0) == limits.perMount }, "I1: o explorador fica com as vagas restantes (\(mountInfo(vi)?.operations ?? -1) de \(limits.perMount) em uso)")
    vi.resume()
    check(waitUntil(20) { indexState(p) == .available }, "I1: volume de volta: o percurso continua sozinho até \"disponível\"")
    check(p.session.indexPathsForTests().contains(Data("d40/f5".utf8)), "I1: índice completo depois da retomada")
    p.close()
    _ = waitUntil(5) { registry.snapshot.operations == 0 }

    // I2: o volume morre com a leitura presa: indisponível.
    vi.remount()
    p = Project(vi.mnt + "/p", listed: false, indexLimit: nil)
    p.session.setIndexListingHookForTests(slowIndex)
    _ = waitUntil(10) { p.tree.root.listed }
    vi.stop()
    _ = waitUntil(9) { indexNotResponding(p) }
    vi.killHelper()
    check(waitUntil(15) { indexState(p) == .unavailable }, "I2: o volume morre com a leitura presa: índice indisponível (\(String(describing: indexState(p))))")
    p.close()
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", vi.mnt], timeout: 30)
    _ = waitUntil(10) { registry.snapshot.operations == 0 }
    vi.attach()

    // I3: fechar o projeto com a leitura presa: a vaga volta quando a chamada voltar.
    vi.remount()
    p = Project(vi.mnt + "/p", listed: false, indexLimit: nil)
    p.session.setIndexListingHookForTests(slowIndex)
    _ = waitUntil(10) { p.tree.root.listed }
    vi.stop()
    _ = waitUntil(9) { indexNotResponding(p) }
    p.close()
    spin(0.5)
    check((mountInfo(vi)?.operations ?? 0) >= 1, "I3: fechado com a leitura presa: a vaga continua ocupada até a chamada voltar")
    vi.resume()
    check(waitUntil(10) { (mountInfo(vi)?.operations ?? 0) == 0 }, "I3: a chamada voltou: resultado descartado e vaga devolvida")

    // I4: uma listagem do explorador presa trava a montagem para o índice.
    vi.resume()
    // Todas as pastas excluídas: o índice só lê a raiz, e nada das pastas entra no cache.
    try! "d*/\n".write(toFile: vi.mnt + "/p/.gitignore", atomically: false, encoding: .utf8)
    vi.remount()
    p = Project(vi.mnt + "/p", listings: 2, indexLimit: nil) // explorador com 2 listagens: sobram vagas livres na montagem
    check(waitUntil(10) { indexState(p) == .available }, "I4: índice disponível (pastas excluídas, nunca lidas pelo índice)")
    vi.stop()
    p.expand(1...40) // pastas excluídas, fora do cache: listagens do explorador ficam presas
    spin(ProjectIndexFairness.stalledAfter + 0.5)
    note("I4: listagens do explorador presas na montagem: \(mountInfo(vi).map { "\($0.operations) em uso, \($0.waiting) esperando" } ?? "nil")")
    let mount = registry.snapshot.mounts.last { $0.point == Data(vi.mnt.utf8) && !$0.sealed }
    check(mount.map { _ in registry.isStalled(p.session.mountForTests()) } == true, "I4: listagem do explorador acima de 5 s: montagem travada para o índice")
    let before = p.session.indexListings
    p.session.injectFSEventsForTests([ProjectFSEvent(path: Data((vi.mnt + "/p/novo").utf8), flags: 0)])
    spin(1.0)
    check(p.session.indexListings == before && !p.session.indexRunning && (mountInfo(vi)?.operations ?? 0) < limits.perMount,
          "I4: com vagas livres, o índice não recebe vaga numa montagem travada (\(mountInfo(vi)?.operations ?? -1) de \(limits.perMount) em uso)")
    vi.resume()
    check(waitUntil(10) { p.session.indexListings > before && indexState(p) == .available }, "I4: a listagem do explorador voltou: o índice volta a pedir vaga e termina")
    p.close()
    vi.detach()
}

// Fim: tudo de volta.
spin(1.0)
for v in twelve + [healthy] { v.detach() }
_ = waitUntil(10) { registry.snapshot.operations == 0 && registry.snapshot.checks == 0 }
check(registry.snapshot.operations == 0 && registry.snapshot.checks == 0, "fim: nenhuma vaga ocupada")
try? FileManager.default.removeItem(atPath: base)
print("\n\(passes) ok, \(failures) falhas")
exit(failures == 0 ? 0 : 1)
