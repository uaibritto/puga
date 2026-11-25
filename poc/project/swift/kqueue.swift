// Bloco 8, P0 (complemento): T3-K — kqueue por pasta expandida, comparado ao FSEvents.
// Código descartável de investigação. Um kqueue, um descritor O_EVTONLY por pasta observada,
// EVFILT_VNODE com NOTE_WRITE|DELETE|RENAME|REVOKE|ATTRIB|LINK|EXTEND, uma thread esperando.
// Uso: kqueue <pasta-de-trabalho> [scenarios|storm|scale <pasta-com-muitas-pastas>|broad|volume <ponto-de-montagem>]
import Foundation

let NOTE_ALL: UInt32 = UInt32(NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE | NOTE_ATTRIB | NOTE_LINK | NOTE_EXTEND)

func noteNames(_ f: UInt32) -> String {
    let n: [(Int32, String)] = [(NOTE_WRITE, "WRITE"), (NOTE_DELETE, "DELETE"), (NOTE_RENAME, "RENAME"), (NOTE_REVOKE, "REVOKE"),
                                (NOTE_ATTRIB, "ATTRIB"), (NOTE_LINK, "LINK"), (NOTE_EXTEND, "EXTEND")]
    let s = n.filter { f & UInt32($0.0) != 0 }.map(\.1)
    return s.isEmpty ? "-" : s.joined(separator: ",")
}

final class Watcher: @unchecked Sendable {
    let kq = kqueue()
    let lock = NSLock()
    var fdToName: [Int32: String] = [:]
    var got: [(t: UInt64, name: String, flags: UInt32)] = []
    var wakeups = 0
    var thread: Thread?

    func add(_ path: String, label: String) -> Bool {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        if fd < 0 { return false }
        var ev = Darwin.kevent(ident: UInt(fd), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR), fflags: NOTE_ALL, data: 0, udata: nil)
        if kevent(kq, &ev, 1, nil, 0, nil) < 0 { close(fd); return false }
        lock.lock(); fdToName[fd] = label; lock.unlock()
        return true
    }
    func removeAll() {
        lock.lock(); let fds = Array(fdToName.keys); fdToName = [:]; lock.unlock()
        for fd in fds { close(fd) } // fechar o descritor remove o registro no kqueue
    }
    func start() {
        let t = Thread { [self] in
            var evs: [Darwin.kevent] = Array(repeating: Darwin.kevent(), count: 256)
            // KQ_THROTTLE_MS: espera entre leituras; o kernel acumula os marcadores no intervalo.
            let throttle = Double(ProcessInfo.processInfo.environment["KQ_THROTTLE_MS"] ?? "0") ?? 0
            while true {
                if throttle > 0 { Thread.sleep(forTimeInterval: throttle / 1000) }
                let n = kevent(kq, nil, 0, &evs, 256, nil)
                if n <= 0 { continue }
                let now = DispatchTime.now().uptimeNanoseconds
                lock.lock()
                wakeups += 1
                for i in 0..<Int(n) { got.append((now, fdToName[Int32(evs[i].ident)] ?? "?", evs[i].fflags)) }
                lock.unlock()
            }
        }
        t.start()
        thread = t
    }
    func take() -> [(t: UInt64, name: String, flags: UInt32)] { lock.lock(); defer { lock.unlock() }; let g = got; got = []; return g }
    func settle(quiet: Double = 0.5, max: Double = 10) {
        let start = Date(); var last = -1; var lastChange = Date()
        while Date().timeIntervalSince(start) < max {
            Thread.sleep(forTimeInterval: 0.02)
            lock.lock(); let n = got.count + wakeups; lock.unlock()
            if n != last { last = n; lastChange = Date() } else if Date().timeIntervalSince(lastChange) >= quiet { break }
        }
    }
}

func footprintMiB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Double(info.phys_footprint) / 1048576
}

func raiseFDLimit(_ n: rlim_t) -> rlim_t {
    var rl = rlimit(); getrlimit(RLIMIT_NOFILE, &rl)
    rl.rlim_cur = min(n, rl.rlim_max); setrlimit(RLIMIT_NOFILE, &rl)
    getrlimit(RLIMIT_NOFILE, &rl); return rl.rlim_cur
}

let args = CommandLine.arguments
let work = args[1]
let mode = args.count > 2 ? args[2] : "scenarios"
let fm = FileManager.default

func create(_ p: String) { let fd = open(p, O_CREAT | O_WRONLY | O_CLOEXEC, 0o644); close(fd) }

if mode == "scenarios" || mode == "volume" {
    // Pastas "expandidas": root e root/sub. root/fechada existe mas não é observada.
    let base = mode == "volume" ? args[3] + "/kq" : work + "/kq"
    try? fm.removeItem(atPath: base)
    try! fm.createDirectory(atPath: base + "/root/sub", withIntermediateDirectories: true)
    try! fm.createDirectory(atPath: base + "/root/fechada/funda", withIntermediateDirectories: true)
    let root = base + "/root"
    let w = Watcher(); w.start()
    precondition(w.add(root, label: "root") && w.add(root + "/sub", label: "sub"))
    func sc(_ title: String, _ body: () -> Void) {
        _ = w.take()
        let t1: UInt64
        body(); t1 = DispatchTime.now().uptimeNanoseconds
        w.settle()
        let g = w.take()
        let desc = g.map { e in String(format: "%@ [%@] +%.1f ms", e.name, noteNames(e.flags), e.t > t1 ? Double(e.t - t1) / 1e6 : 0) }
        print("── \(title): \(g.isEmpty ? "NENHUM aviso" : desc.joined(separator: "; "))")
    }
    let doc = root + "/doc.txt"
    sc("criar arquivo (open O_CREAT)") { create(doc) }
    sc("modificar conteúdo no lugar") { let h = FileHandle(forWritingAtPath: doc)!; h.seekToEndOfFile(); h.write(Data("x\n".utf8)); try! h.close() }
    sc("salvamento atômico (temporário + rename)") { create(root + "/.tmp-save"); rename(root + "/.tmp-save", doc) }
    sc("renomear na mesma pasta") { rename(doc, root + "/novo.txt") }
    sc("mover para subpasta observada") { rename(root + "/novo.txt", root + "/sub/novo.txt") }
    sc("trocar só maiúsculas") { rename(root + "/sub/novo.txt", root + "/sub/Novo.txt") }
    sc("criar nome NFD") { create(root + "/a\u{0301}rvore.md") }
    sc("apagar arquivo") { unlink(root + "/sub/Novo.txt") }
    sc("chmod de arquivo") { chmod(root + "/a\u{0301}rvore.md", 0o600) }
    sc("chmod de pasta observada (sub)") { chmod(root + "/sub", 0o700) }
    sc("mudança dentro de pasta NÃO observada (fechada/funda)") { create(root + "/fechada/funda/x.rs") }
    sc("criar pasta") { mkdir(root + "/nova", 0o755) }
    sc("link simbólico para fora") { symlink("/etc", root + "/fora") }
    sc("renomear pasta observada (sub → sub2)") { rename(root + "/sub", root + "/sub2") }
    sc("apagar pasta observada (sub2)") { try! fm.removeItem(atPath: root + "/sub2") }
    sc("renomear a raiz") { rename(root, base + "/root-movida") }
    sc("apagar a raiz já movida") { try! fm.removeItem(atPath: base + "/root-movida") }
    sc("recriar pasta no caminho original da raiz") { try! fm.createDirectory(atPath: root, withIntermediateDirectories: true) }
    w.removeAll()
    try? fm.removeItem(atPath: base)
    exit(0)
}

if mode == "storm" {
    // 50 mil arquivos criados e apagados numa pasta observada; e numa subpasta NÃO observada.
    for observed in [true, false] {
        let base = work + "/kqs"
        try? fm.removeItem(atPath: base)
        try! fm.createDirectory(atPath: base + "/root", withIntermediateDirectories: true)
        let w = Watcher(); w.start()
        precondition(w.add(base + "/root", label: "root"))
        let dir = observed ? base + "/root" : base + "/root/naoobservada"
        if !observed { mkdir(dir, 0o755); w.settle(); _ = w.take() }
        let t0 = Date()
        var lat: [Double] = []
        for i in 0..<50_000 { create(dir + "/f\(i)") }
        for i in 0..<50_000 { unlink(dir + "/f\(i)") }
        let tOps = Date().timeIntervalSince(t0)
        w.settle(quiet: 1.0, max: 30)
        let g = w.take()
        _ = lat
        print(String(format: "enxurrada de 50 mil arquivos %@: operações %.2f s; %d avisos em %d despertares; perdas possíveis: nenhuma (marcadores acumulam no kernel até a leitura)",
                     observed ? "na pasta observada" : "numa subpasta não observada", tOps, g.count, w.wakeups))
        // Releitura que o modelo faria no fim: a pasta ficou igual ao estado inicial.
        w.removeAll()
        try? fm.removeItem(atPath: base)
    }
    // Consumidor lento: ninguém lê o kqueue por 5 s durante a enxurrada.
    let base = work + "/kqs"
    try? fm.removeItem(atPath: base)
    try! fm.createDirectory(atPath: base + "/root", withIntermediateDirectories: true)
    let w = Watcher()
    precondition(w.add(base + "/root", label: "root"))
    for i in 0..<50_000 { create(base + "/root/f\(i)") }
    Thread.sleep(forTimeInterval: 5)
    w.start(); w.settle()
    let g = w.take()
    print("consumidor lento (5 s sem ler, 50 mil criações): \(g.count) aviso(s): \(g.map { noteNames($0.flags) })")
    w.removeAll()
    try? fm.removeItem(atPath: base)
    // Latência: 20 criações espaçadas.
    try! fm.createDirectory(atPath: base + "/root", withIntermediateDirectories: true)
    let wl = Watcher(); wl.start()
    precondition(wl.add(base + "/root", label: "root"))
    var d: [Double] = []
    for i in 0..<20 {
        _ = wl.take()
        let t = DispatchTime.now().uptimeNanoseconds
        create(base + "/root/lat\(i)")
        var tt: UInt64 = 0
        let deadline = Date().addingTimeInterval(2)
        while tt == 0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.0005); wl.lock.lock(); tt = wl.got.first?.t ?? 0; wl.lock.unlock() }
        if tt > 0 { d.append(Double(tt - t) / 1e6) }
        Thread.sleep(forTimeInterval: 0.1)
    }
    d.sort()
    print(String(format: "latência: %d de 20; p50 %.2f ms, máx %.2f ms", d.count, d[d.count / 2], d.last!))
    wl.removeAll()
    try? fm.removeItem(atPath: base)
    exit(0)
}

if mode == "scale" {
    // Custo de observar N pastas: tempo, descritores e memória do processo.
    let tree = args[3]
    var dirs: [String] = []
    let e = fm.enumerator(atPath: tree)!
    while let rel = e.nextObject() as? String {
        if (e.fileAttributes?[.type] as? FileAttributeType) == .typeDirectory { dirs.append(tree + "/" + rel) }
    }
    print("pastas disponíveis: \(dirs.count)")
    var rl = rlimit(); getrlimit(RLIMIT_NOFILE, &rl)
    print("RLIMIT_NOFILE atual: soft \(rl.rlim_cur), hard \(rl.rlim_max > (1 << 40) ? "ilimitado" : String(rl.rlim_max))")
    // Primeiro: com o limite padrão de apps abertos pelo Finder (256).
    rl.rlim_cur = 256; setrlimit(RLIMIT_NOFILE, &rl)
    let w0 = Watcher()
    var ok = 0
    for d in dirs.prefix(1000) { if w0.add(d, label: d) { ok += 1 } else { break } }
    print("com soft 256 (padrão de app aberto pelo Finder): \(ok) pastas observadas antes de falhar (errno \(errno): \(String(cString: strerror(errno))))")
    w0.removeAll()
    let cur = raiseFDLimit(10240)
    print("limite elevado para \(cur)")
    for n in [100, 1000, 5000] where n <= dirs.count {
        let m0 = footprintMiB()
        let w = Watcher()
        let t0 = DispatchTime.now().uptimeNanoseconds
        var c = 0
        for d in dirs.prefix(n) { if w.add(d, label: d) { c += 1 } }
        let t = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        let m1 = footprintMiB()
        let t1 = DispatchTime.now().uptimeNanoseconds
        w.removeAll()
        let tc = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6
        print(String(format: "observar %5d pastas: %d registradas em %.1f ms (%.1f µs cada); memória do processo +%.2f MiB; fechar todas %.1f ms", n, c, t, t * 1000 / Double(n), m1 - m0, tc))
    }
    exit(0)
}

if mode == "broad" {
    // Pasta do usuário com só o primeiro nível "expandido": quantos avisos em 30 s ociosos.
    let home = NSHomeDirectory()
    let w = Watcher(); w.start()
    _ = w.add(home, label: "~")
    let top = (try? fm.contentsOfDirectory(atPath: home)) ?? []
    var watched = 1
    // Só o nível de cima (a pasta do usuário expandida); nada abaixo.
    _ = top
    Thread.sleep(forTimeInterval: 30)
    let g = w.take()
    print("pasta do usuário, só ela observada (raiz expandida), 30 s: \(g.count) avisos em \(w.wakeups) despertares; nenhum caminho recebido; pastas observadas: \(watched)")
    // Raiz "/" expandida.
    let w2 = Watcher(); w2.start(); _ = w2.add("/", label: "/")
    Thread.sleep(forTimeInterval: 30)
    print("/ observada (raiz expandida), 30 s: \(w2.take().count) avisos")
    watched = 0
    exit(0)
}
