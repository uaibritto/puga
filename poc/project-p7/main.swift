// Bloco 8, P7: chamadas de listagem presas num volume que de fato não responde
// (ADR 0006, seção 7, item 6; investigação (b)). Código de medição, descartável.
//
// Como o volume deixa de responder: uma imagem de disco (hdiutil, -nobrowse, sem sudo) é
// servida por um processo do próprio usuário, o `diskimages-helper`. Com `SIGSTOP` nele, a
// E/S do volume fica pendente: uma leitura de pasta fora do cache fica presa no kernel em
// espera não interrompível (estado `U`), até `SIGCONT`. Nada é simulado no Puga.
//
// Cenários:
//   S1 chamadas diretas (openat + readdir, como a T1) em 1, 8 e 32 pastas, e 8 tentativas
//      na mesma pasta: threads, descritores, memória, o que ainda responde, a volta;
//   S2 a sessão real do projeto (núcleo, fronteira, camada, observação), com 8 listagens
//      simultâneas (valor provisório): fila, pastas em cache, conferência da raiz,
//      "Atualizar" numa pasta presa, encerrar com listagens presas;
//   S3 o processo da imagem morre com chamadas presas;
//   S4 ejetar (normal e forçado) com chamadas presas;
//   S5 sair do processo com uma chamada presa.

import Darwin
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - Utilitários

func run(_ path: String, _ args: [String], timeout: Double = 60) -> (status: Int32?, seconds: Double) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    let t = Date()
    try? p.run()
    let end = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < end { usleep(10_000) }
    if p.isRunning { return (nil, Date().timeIntervalSince(t)) } // não terminou no prazo
    return (p.terminationStatus, Date().timeIntervalSince(t))
}

func threadCount() -> Int {
    var list: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return -1 }
    for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
    vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
    return Int(count)
}

func openFDs() -> Int {
    var n = 0
    for fd in 0..<4096 where fcntl(Int32(fd), F_GETFD) != -1 { n += 1 }
    return n
}

func residentMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
}

func helperPids() -> Set<Int32> {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-u", String(getuid()), "diskimages-helper"]
    let pipe = Pipe()
    p.standardOutput = pipe
    try? p.run(); p.waitUntilExit()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return Set(out.split(separator: "\n").compactMap { Int32($0) })
}

let base = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : NSTemporaryDirectory() + "orka-p7"
let dmg = base + "/trava.dmg", mnt = base + "/mnt"
nonisolated(unsafe) var helper: Int32 = 0

/// Monta de novo (cache frio) e acha o processo que serve a imagem.
func remount() {
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
    let before = helperPids()
    precondition(run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]).status == 0, "attach")
    let fresh = helperPids().subtracting(before)
    precondition(fresh.count == 1, "processo da imagem não identificado: \(fresh)")
    helper = fresh.first!
}

func stopVolume() { kill(helper, SIGSTOP) }
func resumeVolume() { kill(helper, SIGCONT) }

/// Lista como a T1: abre a pasta pelo descritor da pai (sem seguir links) e lê tudo.
func listT1(_ parent: Int32, _ name: String) -> (Int, Int32) {
    let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 { return (-1, errno) }
    guard let d = fdopendir(fd) else { close(fd); return (-1, errno) }
    var n = 0
    errno = 0
    while readdir(d) != nil { n += 1 }
    let e = errno
    closedir(d)
    return (n, e)
}

final class Tracker: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0
    private var results: [(Int, Int32, Double)] = []
    func finish(_ n: Int, _ e: Int32, _ t: Double) { lock.withLock { done += 1; results.append((n, e, t)) } }
    var finished: Int { lock.withLock { done } }
    var all: [(Int, Int32, Double)] { lock.withLock { results } }
}

/// Começa `names.count` listagens, cada uma numa thread própria (como uma tentativa nova).
func startListings(_ names: [String], root: Int32, tracker: Tracker) {
    for name in names {
        let t = Thread {
            let t0 = Date()
            let (n, e) = listT1(root, name)
            tracker.finish(n, e, Date().timeIntervalSince(t0))
        }
        t.stackSize = 512 * 1024
        t.start()
    }
}

func waitFor(_ timeout: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    return cond()
}

func line(_ s: String) { print(s) }

// MARK: - S5 (processo filho): sair com uma chamada presa

if CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "filho-sair" {
    // O pai já suspendeu o volume. Uma thread fica presa; a principal tenta sair.
    let root = open(mnt, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    let tr = Tracker()
    startListings(["d33"], root: root, tracker: tr)
    usleep(500_000)
    exit(0)
}

// MARK: - Preparação

try? FileManager.default.removeItem(atPath: base)
try! FileManager.default.createDirectory(atPath: mnt, withIntermediateDirectories: true)
precondition(run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "64m", "-fs", "APFS", "-volname", "P7TRAVA", dmg]).status == 0)
precondition(run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]).status == 0)
for d in 1...40 {
    try! FileManager.default.createDirectory(atPath: "\(mnt)/d\(d)", withIntermediateDirectories: true)
    for f in 1...50 { close(open("\(mnt)/d\(d)/f\(f)", O_CREAT | O_WRONLY, 0o644)) }
}
line("# Bloco 8, P7: listagens presas num volume que não responde\n")
line("Volume: imagem APFS de 64 MB, 40 pastas de 50 arquivos; sem resposta por SIGSTOP no `diskimages-helper` do usuário.\n")

// MARK: - S1: chamadas diretas

line("## S1. Chamadas presas (openat + readdir, uma thread por chamada)\n")
line("| Chamadas | Presas depois de 2 s | Threads (+) | Descritores (+) | Memória residente (+) | Pasta em cache | `stat` na raiz | Volta depois de SIGCONT |")
line("| --- | --- | --- | --- | --- | --- | --- | --- |")
for (label, names) in [("1 pasta", ["d1"]), ("8 pastas", (1...8).map { "d\($0)" }), ("32 pastas", (1...32).map { "d\($0)" }),
                       ("8 tentativas na mesma pasta", Array(repeating: "d5", count: 8))] {
    remount()
    let root = open(mnt, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    _ = listT1(root, "d40") // em cache antes de parar
    let th0 = threadCount(), fd0 = openFDs(), mem0 = residentMB()
    stopVolume()
    let tr = Tracker()
    startListings(names, root: root, tracker: tr)
    usleep(2_000_000)
    let stuck = names.count - tr.finished
    let th = threadCount() - th0, fd = openFDs() - fd0, mem = residentMB() - mem0
    // O que ainda responde com o volume parado.
    let cached = Tracker()
    startListings(["d40"], root: root, tracker: cached)
    let cachedOK = waitFor(1) { cached.finished == 1 }
    let statTracker = Tracker()
    Thread { let t0 = Date(); var st = stat(); let r = stat(mnt, &st); statTracker.finish(Int(r), errno, Date().timeIntervalSince(t0)) }.start()
    let statOK = waitFor(1) { statTracker.finished == 1 }
    let t0 = Date()
    resumeVolume()
    _ = waitFor(30) { tr.finished == names.count && cached.finished == 1 && statTracker.finished == 1 }
    let back = Date().timeIntervalSince(t0)
    let ok = tr.all.filter { $0.0 == 52 }.count // 50 arquivos, mais "." e ""
    usleep(200_000)
    line(String(format: "| %@ | %d de %d | %+d | %+d | %+.1f MB | %@ | %@ | %.0f ms; %d de %d completas; threads %+d, descritores %+d |",
                label, stuck, names.count, th, fd, mem, cachedOK ? "responde" : "presa", statOK ? "responde" : "presa",
                back * 1000, ok, names.count, threadCount() - th0, openFDs() - fd0))
    close(root)
}

// MARK: - S3: o processo da imagem morre com chamadas presas

line("\n## S3. O processo da imagem morre (SIGKILL) com 4 chamadas presas\n")
do {
    remount()
    let root = open(mnt, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    let fd0 = openFDs()
    stopVolume()
    let tr = Tracker()
    startListings((1...4).map { "d\($0)" }, root: root, tracker: tr)
    usleep(1_000_000)
    let t0 = Date()
    kill(helper, SIGKILL)
    let returned = waitFor(30) { tr.finished == 4 }
    let errs = Set(tr.all.map { $0.1 }).map { $0 == 0 ? "0" : String(cString: strerror($0)) }.sorted()
    var sfs = statfs()
    let still = statfs(mnt, &sfs) == 0 && String(cString: withUnsafeBytes(of: &sfs.f_mntonname) { $0.baseAddress!.assumingMemoryBound(to: CChar.self) }).hasSuffix("/mnt")
    line(String(format: "- Chamadas presas voltaram: %@ em %.0f ms; erros: %@; entradas lidas: %@.", returned ? "sim" : "não", Date().timeIntervalSince(t0) * 1000,
                errs.joined(separator: ", "), tr.all.map { String($0.0) }.joined(separator: ", ")))
    line("- Volume ainda montado depois: \(still ? "sim" : "não"); descritores do processo: \(openFDs() - fd0 >= 0 ? "+" : "")\(openFDs() - fd0).")
    line("- Uma listagem completa tem 52 entradas (50 arquivos, mais \".\" e \"..\"): uma contagem menor sem erro é uma leitura parcial que parece completa.")
    close(root)
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
    _ = run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg])
    helper = helperPids().max() ?? 0
}

// MARK: - S4: ejetar com chamadas presas

line("\n## S4. Ejetar com 4 chamadas presas\n")
for force in [false, true] {
    remount()
    let root = open(mnt, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    stopVolume()
    let tr = Tracker()
    startListings((1...4).map { "d\($0)" }, root: root, tracker: tr)
    usleep(1_000_000)
    close(root) // o Puga solta o descritor da raiz no REVOKE; aqui, antes de ejetar
    let r = run("/usr/bin/hdiutil", force ? ["detach", "-force", mnt] : ["detach", mnt], timeout: 10)
    let detachText = r.status == nil ? String(format: "não terminou em %.0f s", r.seconds) : String(format: "terminou em %.1f s com código %d", r.seconds, r.status!)
    resumeVolume()
    let back = waitFor(30) { tr.finished == 4 }
    let errs = Set(tr.all.map { $0.1 }).map { $0 == 0 ? "0" : String(cString: strerror($0)) }.sorted()
    line("- `hdiutil detach\(force ? " -force" : "")` com o volume parado: \(detachText). Depois de SIGCONT, as chamadas voltaram: \(back ? "sim" : "não") (erros: \(errs.joined(separator: ", "))).")
}

// MARK: - S5: sair do processo com uma chamada presa

line("\n## S5. Sair do processo com uma chamada presa\n")
do {
    remount()
    stopVolume()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["filho-sair", base]
    try! child.run()
    let t0 = Date()
    let exited = waitFor(5) { !child.isRunning }
    line(String(format: "- `exit(0)` com uma thread presa: o processo %@ (%.1f s).", exited ? "terminou" : "NÃO terminou", Date().timeIntervalSince(t0)))
    var killed = exited
    if !exited {
        kill(child.processIdentifier, SIGKILL)
        killed = waitFor(5) { !child.isRunning }
        line("- `SIGKILL` com o volume ainda parado: o processo \(killed ? "terminou" : "NÃO terminou").")
    }
    let t1 = Date()
    resumeVolume()
    if !killed {
        let after = waitFor(15) { !child.isRunning }
        line(String(format: "- Depois de SIGCONT: o processo %@ em %.1f s.", after ? "terminou" : "não terminou", Date().timeIntervalSince(t1)))
    }
}

_ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt], timeout: 30)
line("\n(S2, a sessão real do projeto, roda no programa `sessao`.)")
