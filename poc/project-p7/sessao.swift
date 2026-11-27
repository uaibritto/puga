// Bloco 8, P7, S2: a sessão real do projeto (núcleo, fronteira, camada, observação) com
// listagens presas num volume que não responde. Compilado com app/Sources (sem o
// main.swift do app) e os bindings do UniFFI. Código de medição, descartável.

import AppKit
import Darwin

setvbuf(stdout, nil, _IOLBF, 0)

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

func threadCount() -> Int {
    var list: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return -1 }
    for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
    vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
    return Int(count)
}

func openFDs() -> Int { (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }

func helperPids() -> Set<Int32> {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-u", String(getuid()), "diskimages-helper"]
    let pipe = Pipe()
    p.standardOutput = pipe
    try? p.run(); p.waitUntilExit()
    return Set(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int32($0) })
}

@MainActor
func waitUntil(_ timeout: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    return cond()
}

@MainActor
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

let base = NSTemporaryDirectory() + "orka-p7s"
let dmg = base + "/trava.dmg", mnt = base + "/mnt"
try? FileManager.default.removeItem(atPath: base)
try! FileManager.default.createDirectory(atPath: mnt, withIntermediateDirectories: true)
precondition(run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "64m", "-fs", "APFS", "-volname", "P7SESSAO", dmg]) == 0)
precondition(run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) == 0)
for d in 1...40 {
    for top in ["", "comum/"] {
        try! FileManager.default.createDirectory(atPath: "\(mnt)/\(top)d\(d)", withIntermediateDirectories: true)
        for f in 1...50 { close(open("\(mnt)/\(top)d\(d)/f\(f)", O_CREAT | O_WRONLY, 0o644)) }
    }
}
let realMnt = String(cString: realpath(mnt, nil)!)

nonisolated(unsafe) var helper: Int32 = 0
func remount() {
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
    let before = helperPids()
    precondition(run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) == 0)
    let fresh = helperPids().subtracting(before)
    precondition(fresh.count == 1)
    helper = fresh.first!
}

/// Pilhas das threads do próprio processo (`sample`, sem sudo): quais funções do Puga
/// aparecem nas threads presas.
func stuckFrames() -> [String] {
    let out = NSTemporaryDirectory() + "orka-p7-sample-\(getpid()).txt"
    _ = run("/usr/bin/sample", [String(getpid()), "1", "-file", out], timeout: 30)
    let text = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(atPath: out)
    let marks = ["syncFolderWatchers", "projectOpenFolder", "pumpNow", "received", "handleCheck", "tick",
                 "ProjectRoot.list", "list_request", "read_verified", "readdir", "openat", "__open", "getattrlist", "fcntl", "check"]
    var found: [String] = []
    for m in marks where text.contains(m) { found.append(m) }
    return found
}

/// Lê uma pasta para deixá-la em cache antes de parar o volume.
func warm(_ name: String) { if let d = opendir("\(mnt)/\(name)") { while readdir(d) != nil {}; closedir(d) } }

let settings = ProjectObservationSettings(relistInterval: 0.05, rootCheckInterval: 0.3, rootCheckTimeout: 1.0)
let listingsLimit = ProjectExplorerProvisional.maxConcurrentListings // provisório (8)

@MainActor
final class Probe {
    var opened = false
    var roots: [ProjectRootState] = []
    var batches = 0
    func attach(_ s: ProjectSession) {
        s.onOpened = { [unowned self] _ in opened = true }
        s.onRootState = { [unowned self] r in roots.append(r) }
        s.onChange = { [unowned self] _ in batches += 1 }
    }
}

@MainActor
func openSession(_ root: String = realMnt) -> (ProjectSession, Probe, ProjectDescriptorBudget) {
    let budget = ProjectDescriptorBudget(capacity: 64)
    let s = ProjectSession(rootPath: Data(root.utf8), home: Data(NSHomeDirectory().utf8), budget: budget,
                           maxConcurrentListings: listingsLimit, observation: settings)
    let p = Probe()
    p.attach(s)
    precondition(waitUntil(10) { p.opened && s.state(.root)?.listed == true }, "abertura")
    return (s, p, budget)
}

func describe(_ s: ProjectRootState) -> String {
    switch s {
    case .found: "encontrada"
    case .replaced: "substituída"
    case .notFound: "não encontrada"
    case .volumeGone: "volume indisponível"
    case .unverifiable(_, let c): "não verificável (\(c))"
    case .notResponding: "não responde"
    }
}

print("## S2. Sessão real do projeto (pasta ampla: raiz do volume), \(listingsLimit) listagens simultâneas\n")

// ── S2a: fila, pastas em cache, conferência da raiz, "Atualizar", encerrar ──
remount()
do {
    let th0 = threadCount(), fd0 = openFDs()
    let (s, p, budget) = openSession()
    warm("d39"); warm("d40")
    spin(0.5)
    p.roots.removeAll()
    let thOpen = threadCount(), fdOpen = openFDs()
    kill(helper, SIGSTOP)
    var ids: [Int: ProjectFolderID] = [:]
    for d in 1...12 { ids[d] = try! s.expand(.root, name: Data("d\(d)".utf8)) }
    spin(2.0)
    print("- 12 pastas fora do cache expandidas com o volume parado: \(s.listingsInFlight) listagens presas, \(s.listingsQueued) na fila, \((1...12).filter { s.state(ids[$0]!)?.listed == true }.count) listadas.")
    print("  Funções nas pilhas do processo (amostra de 1 s): \(stuckFrames().joined(separator: ", ")).")
    print("  Threads \(threadCount() - thOpen >= 0 ? "+" : "")\(threadCount() - thOpen), descritores \(openFDs() - fdOpen >= 0 ? "+" : "")\(openFDs() - fdOpen) em relação ao projeto aberto.")
    for d in [39, 40] { ids[d] = try! s.expand(.root, name: Data("d\(d)".utf8)) }
    let cachedListed = waitUntil(3) { s.state(ids[39]!)?.listed == true && s.state(ids[40]!)?.listed == true }
    print("- Duas pastas em cache expandidas depois: \(cachedListed ? "listadas" : "NÃO listadas em 3 s") (fila: \(s.listingsQueued); presas: \(s.listingsInFlight)).")
    let roots = Set(p.roots.map(describe)).sorted()
    print("- Conferências da raiz nesse tempo (a cada 0,3 s, tempo limite 1 s): \(roots.isEmpty ? "nenhum resultado" : roots.joined(separator: ", ")); conferência pendente agora: \(s.isRootCheckPending ? "sim" : "não").")
    let before = (s.listingsInFlight, s.listingsQueued)
    try? s.refresh(ids[1]!)
    spin(0.5)
    print("- \"Atualizar\" numa pasta presa (d1): presas \(before.0) → \(s.listingsInFlight), fila \(before.1) → \(s.listingsQueued).")
    let batchesAtClose = s.deliveredBatches
    let t0 = Date()
    s.close()
    let closeMs = Date().timeIntervalSince(t0) * 1000
    spin(0.5)
    print(String(format: "- Encerrar com listagens presas: %.1f ms na thread principal; orçamento em uso: %llu; threads presas continuam: %d.", closeMs, budget.inUse, threadCount() - th0))
    let t1 = Date()
    kill(helper, SIGCONT)
    _ = waitUntil(10) { s.listingsInFlight == 0 && s.listingsQueued == 0 }
    spin(1.0)
    print(String(format: "- Depois de SIGCONT: as presas terminaram em %.0f ms; entregas depois do encerramento: %d; threads %+d e descritores %+d em relação ao início.",
                 Date().timeIntervalSince(t1) * 1000, s.deliveredBatches - batchesAtClose, threadCount() - th0, openFDs() - fd0))
}

// ── S2c: projeto comum (FSEvents, sem kqueue por pasta): o caminho da listagem isolado ──
print("\n### S2c. Projeto comum na mesma imagem (FSEvents), \(listingsLimit) listagens simultâneas\n")
remount()
do {
    let (s, p, _) = openSession(realMnt + "/comum")
    warm("comum/d39"); warm("comum/d40")
    spin(0.5)
    p.roots.removeAll()
    let thOpen = threadCount(), fdOpen = openFDs()
    kill(helper, SIGSTOP)
    var ids: [Int: ProjectFolderID] = [:]
    for d in 1...12 { ids[d] = try! s.expand(.root, name: Data("d\(d)".utf8)) }
    spin(2.0)
    print("- 12 pastas fora do cache: \(s.listingsInFlight) presas, \(s.listingsQueued) na fila, \((1...12).filter { s.state(ids[$0]!)?.listed == true }.count) listadas; threads +\(threadCount() - thOpen), descritores +\(openFDs() - fdOpen).")
    print("  Funções nas pilhas do processo: \(stuckFrames().joined(separator: ", ")).")
    for d in [39, 40] { ids[d] = try! s.expand(.root, name: Data("d\(d)".utf8)) }
    let cachedListed = waitUntil(3) { s.state(ids[39]!)?.listed == true && s.state(ids[40]!)?.listed == true }
    print("- Duas pastas em cache expandidas depois: \(cachedListed ? "listadas" : "NÃO listadas em 3 s") (fila: \(s.listingsQueued); presas: \(s.listingsInFlight)).")
    print("- Conferências da raiz (a cada 0,3 s, tempo limite 1 s): \(Set(p.roots.map(describe)).sorted().joined(separator: ", ")); pendente agora: \(s.isRootCheckPending ? "sim" : "não").")
    let before = (s.listingsInFlight, s.listingsQueued)
    try? s.refresh(ids[1]!)
    spin(0.5)
    print("- \"Atualizar\" numa pasta presa (d1): presas \(before.0) → \(s.listingsInFlight), fila \(before.1) → \(s.listingsQueued).")
    kill(helper, SIGCONT)
    let ok = waitUntil(10) { (1...12).allSatisfy { s.state(ids[$0]!)?.listed == true } }
    print("- Depois de SIGCONT: as 12 pastas listadas: \(ok ? "sim" : "não"); completas: \((1...12).filter { s.state(ids[$0]!)?.entryCount == 50 }.count) de 12.")
    s.close()
    spin(0.3)
}

print("\n### S2d. Projeto comum: o processo da imagem morre com listagens presas\n")
for attempt in 1...3 {
    remount()
    let (s, p, _) = openSession(realMnt + "/comum")
    p.roots.removeAll()
    kill(helper, SIGSTOP)
    var ids: [Int: ProjectFolderID] = [:]
    for d in 1...8 { ids[d] = try! s.expand(.root, name: Data("d\(d)".utf8)) }
    spin(1.0)
    kill(helper, SIGKILL)
    _ = waitUntil(10) { s.listingsInFlight == 0 && s.listingsQueued == 0 }
    spin(1.5)
    var outcome: [String: Int] = [:]
    for d in 1...8 {
        guard let st = s.state(ids[d]!) else { outcome["pasta fora do modelo", default: 0] += 1; continue }
        let key: String
        if let e = st.error { key = "erro \(e)" }
        else if st.listed { key = st.entryCount == 50 ? "listada completa (50)" : "LISTADA INCOMPLETA (\(st.entryCount))" }
        else { key = "sem listagem, sem erro" }
        outcome[key, default: 0] += 1
    }
    print("- Tentativa \(attempt): " + outcome.sorted { $0.key < $1.key }.map { "\($0.value)× \($0.key)" }.joined(separator: "; ")
          + "; raiz: " + Set(p.roots.map(describe)).sorted().joined(separator: ", "))
    s.close()
    spin(0.3)
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
}

// ── S2b: o volume morre com listagens presas: o núcleo aceita leitura parcial? ──
print("\n### S2b. O processo da imagem morre com 8 listagens presas\n")
for attempt in 1...3 {
    remount()
    let (s, p, _) = openSession()
    p.roots.removeAll()
    kill(helper, SIGSTOP)
    var ids: [Int: ProjectFolderID] = [:]
    for d in 1...8 { ids[d] = try! s.expand(.root, name: Data("d\(d)".utf8)) }
    spin(1.0)
    kill(helper, SIGKILL)
    _ = waitUntil(10) { s.listingsInFlight == 0 && s.listingsQueued == 0 }
    spin(1.5)
    var outcome: [String: Int] = [:]
    for d in 1...8 {
        guard let st = s.state(ids[d]!) else { outcome["pasta fora do modelo", default: 0] += 1; continue }
        let key: String
        if let e = st.error { key = "erro \(e)" + (st.listed ? " (com listagem anterior)" : "") }
        else if st.listed { key = st.entryCount == 50 ? "listada completa (50)" : "LISTADA INCOMPLETA (\(st.entryCount))" }
        else { key = "sem listagem, sem erro" }
        outcome[key, default: 0] += 1
    }
    print("- Tentativa \(attempt): " + outcome.sorted { $0.key < $1.key }.map { "\($0.value)× \($0.key)" }.joined(separator: "; ")
          + "; raiz: " + (Set(p.roots.map(describe)).sorted().joined(separator: ", ")))
    s.close()
    spin(0.3)
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
}
_ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
try? FileManager.default.removeItem(atPath: base)
exit(0)
