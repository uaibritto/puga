// Bloco 8, P0: comportamento real do FSEvents (código descartável de investigação).
// Uso: fsevents <pasta-de-trabalho> [broad]
//   cenários numa pasta descartável: criar, modificar, salvamento atômico (como o Puga e
//   como Data.write(.atomic)), renomear, mover, apagar, só maiúsculas, nome NFD, pasta
//   renomeada, enxurrada de 50 mil arquivos (com consumidor normal e lento), fluxo por
//   pasta × por item, raiz renomeada e apagada, latência.
//   broad: 30 s ociosos observando a pasta do usuário e "/", só contagens agregadas.
import Foundation
import CoreServices

final class Recorder: @unchecked Sendable {
    struct Ev { let t: UInt64; let path: String; let flags: UInt32; let fileID: UInt64?; let docID: UInt64?; let id: UInt64 }
    let lock = NSLock()
    var evs: [Ev] = []
    var callbacks = 0
    var slowFirst = 0.0
    func take() -> [Ev] { lock.lock(); defer { lock.unlock() }; let e = evs; evs = []; return e }
}

let callback: FSEventStreamCallback = { _, info, n, paths, flags, ids in
    let r = Unmanaged<Recorder>.fromOpaque(info!).takeUnretainedValue()
    let now = DispatchTime.now().uptimeNanoseconds
    let arr = unsafeBitCast(paths, to: NSArray.self)
    var batch: [Recorder.Ev] = []
    for i in 0..<n {
        var path = "", fid: UInt64? = nil, did: UInt64? = nil
        if let d = arr[i] as? NSDictionary {
            path = d[kFSEventStreamEventExtendedDataPathKey as String] as? String ?? ""
            fid = (d[kFSEventStreamEventExtendedFileIDKey as String] as? NSNumber)?.uint64Value
            did = (d[kFSEventStreamEventExtendedDocIDKey as String] as? NSNumber)?.uint64Value
        } else if let s = arr[i] as? String { path = s }
        batch.append(.init(t: now, path: path, flags: flags[i], fileID: fid, docID: did, id: ids[i]))
    }
    r.lock.lock(); r.evs += batch; r.callbacks += 1; let slow = r.slowFirst; r.slowFirst = 0; r.lock.unlock()
    if slow > 0 { Thread.sleep(forTimeInterval: slow) }
}

func makeStream(_ root: String, _ r: Recorder, fileEvents: Bool = true, latency: Double = 0.05, queue: DispatchQueue) -> FSEventStreamRef {
    var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(r).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    var fl = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagUseExtendedData | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateWithDocID)
    if fileEvents { fl |= UInt32(kFSEventStreamCreateFlagFileEvents) }
    let s = FSEventStreamCreate(nil, callback, &ctx, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, fl)!
    FSEventStreamSetDispatchQueue(s, queue)
    precondition(FSEventStreamStart(s))
    return s
}

func stop(_ s: FSEventStreamRef) { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) }

func flagNames(_ f: UInt32) -> String {
    let names: [(Int, String)] = [
        (kFSEventStreamEventFlagMustScanSubDirs, "MustScanSubDirs"), (kFSEventStreamEventFlagUserDropped, "UserDropped"),
        (kFSEventStreamEventFlagKernelDropped, "KernelDropped"), (kFSEventStreamEventFlagRootChanged, "RootChanged"),
        (kFSEventStreamEventFlagMount, "Mount"), (kFSEventStreamEventFlagUnmount, "Unmount"),
        (kFSEventStreamEventFlagItemCreated, "Created"), (kFSEventStreamEventFlagItemRemoved, "Removed"),
        (kFSEventStreamEventFlagItemInodeMetaMod, "InodeMeta"), (kFSEventStreamEventFlagItemRenamed, "Renamed"),
        (kFSEventStreamEventFlagItemModified, "Modified"), (kFSEventStreamEventFlagItemFinderInfoMod, "FinderInfo"),
        (kFSEventStreamEventFlagItemChangeOwner, "Owner"), (kFSEventStreamEventFlagItemXattrMod, "Xattr"),
        (kFSEventStreamEventFlagItemIsFile, "File"), (kFSEventStreamEventFlagItemIsDir, "Dir"),
        (kFSEventStreamEventFlagItemIsSymlink, "Link"), (kFSEventStreamEventFlagItemCloned, "Cloned"),
    ]
    let s = names.filter { f & UInt32($0.0) != 0 }.map(\.1)
    return s.isEmpty ? "(nenhuma)" : s.joined(separator: ",")
}

func inode(_ p: String) -> UInt64? {
    var st = stat()
    return lstat(p, &st) == 0 ? UInt64(st.st_ino) : nil
}
func docID(_ p: String) -> Int? {
    (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.documentIdentifierKey]))?.documentIdentifier
}

/// Espera até não chegar evento novo por `quiet` segundos (máximo `max`).
func settle(_ r: Recorder, quiet: Double = 0.6, max: Double = 10) {
    let start = Date()
    var last = -1, lastChange = Date()
    while Date().timeIntervalSince(start) < max {
        Thread.sleep(forTimeInterval: 0.05)
        r.lock.lock(); let n = r.evs.count + r.callbacks; r.lock.unlock()
        if n != last { last = n; lastChange = Date() } else if Date().timeIntervalSince(lastChange) >= quiet { break }
    }
}

let work = CommandLine.arguments[1]
let fm = FileManager.default
let q = DispatchQueue(label: "p0.fsevents")

if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "broad" {
    // Raízes amplas: quantidade de eventos com o sistema "ocioso" (só contagens agregadas
    // pelo primeiro componente do caminho, sem nomes de arquivos).
    for (label, root) in [("pasta do usuário", NSHomeDirectory()), ("/", "/")] {
        for fileEvents in [false, true] {
            let r = Recorder()
            let s = makeStream(root, r, fileEvents: fileEvents, latency: 0.1, queue: q)
            Thread.sleep(forTimeInterval: 30)
            stop(s)
            let evs = r.take()
            var by: [String: Int] = [:]
            for e in evs {
                let rel = root == "/" ? String(e.path.dropFirst()) : String(e.path.dropFirst(root.count + 1))
                let first = rel.split(separator: "/").first.map(String.init) ?? "(raiz)"
                let key = (root == "/" && first == "Users") ? "Users" : (first.hasPrefix(".") ? "(oculta)" : first)
                by[key, default: 0] += 1
            }
            let top = by.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            let musts = evs.filter { $0.flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }.count
            print("\(label), \(fileEvents ? "por item" : "por pasta"), 30 s: \(evs.count) eventos em \(r.callbacks) entregas; MustScanSubDirs=\(musts); maiores: \(top)")
        }
    }
    exit(0)
}

if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "basic" {
    // Cenários básicos (para volumes como exFAT): criar, renomear, apagar, por item.
    try? fm.removeItem(atPath: work)
    try! fm.createDirectory(atPath: work, withIntermediateDirectories: true)
    let rb = Recorder()
    let s = makeStream(work, rb, queue: q)
    Thread.sleep(forTimeInterval: 0.5); _ = rb.take()
    for (title, op) in [("criar", { _ = open(work + "/a.txt", O_CREAT | O_WRONLY, 0o644) }),
                        ("renomear", { rename(work + "/a.txt", work + "/b.txt") }),
                        ("apagar", { unlink(work + "/b.txt") })] as [(String, () -> Void)] {
        op(); settle(rb)
        let e = rb.take()
        print("\(title): \(e.count) eventos \(e.map { "[\(flagNames($0.flags))] fileID=\($0.fileID.map(String.init) ?? "–")" })")
    }
    stop(s)
    exit(0)
}

if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "matrix" {
    // Enxurrada (criar e apagar 50 mil arquivos) em cada combinação de granularidade e latência.
    try? fm.removeItem(atPath: work)
    try! fm.createDirectory(atPath: work + "/m", withIntermediateDirectories: true)
    let mroot = (work + "/m" as NSString).resolvingSymlinksInPath
    for fileEvents in [true, false] {
        for lat in [0.05, 0.3, 1.0] {
            let rm = Recorder()
            let s = makeStream(mroot, rm, fileEvents: fileEvents, latency: lat, queue: q)
            Thread.sleep(forTimeInterval: 0.3)
            _ = rm.take()
            let dir = mroot + "/storm"
            let t0 = Date()
            try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for i in 0..<50_000 { let fd = open(dir + "/f\(i)", O_CREAT | O_WRONLY, 0o644); close(fd) }
            try! fm.removeItem(atPath: dir)
            let tOps = Date().timeIntervalSince(t0)
            settle(rm, quiet: max(1.0, lat * 3), max: 60)
            let evs = rm.take()
            let drops = evs.filter { $0.flags & UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped) != 0 }.count
            print(String(format: "%@, latency %.2f: ops %.2f s; %6d eventos em %5d entregas; perdas=%d; caminhos distintos=%d",
                         fileEvents ? "por item " : "por pasta", lat, tOps, evs.count, rm.callbacks, drops, Set(evs.map(\.path)).count))
            stop(s)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }
    try? fm.removeItem(atPath: work)
    exit(0)
}

try? fm.removeItem(atPath: work)
try! fm.createDirectory(atPath: work + "/root/sub", withIntermediateDirectories: true)
let root = (work + "/root" as NSString).resolvingSymlinksInPath
let r = Recorder()
var stream = makeStream(root, r, queue: q)
Thread.sleep(forTimeInterval: 0.5)
_ = r.take()

func scenario(_ title: String, _ body: () -> Void) {
    let t0 = DispatchTime.now().uptimeNanoseconds
    body()
    let t1 = DispatchTime.now().uptimeNanoseconds
    settle(r)
    let evs = r.take()
    print("\n── \(title)  (\(evs.count) eventos)")
    for e in evs {
        let rel = e.path.hasPrefix(root) ? "." + e.path.dropFirst(root.count) : e.path
        let lat = e.t > t1 ? Double(e.t - t1) / 1e6 : -Double(t1 - e.t) / 1e6
        print(String(format: "   +%7.1f ms  %@  [%@]  fileID=%@ docID=%@", lat, rel, flagNames(e.flags),
                     e.fileID.map { String($0) } ?? "–", e.docID.map { String($0) } ?? "–"))
    }
    _ = t0
}

let doc = root + "/doc.txt"
scenario("criar arquivo") { fm.createFile(atPath: doc, contents: Data("um\n".utf8)) }
print("   inode=\(inode(doc) ?? 0) docID=\(docID(doc).map(String.init) ?? "–")")
scenario("modificar no lugar") { let h = FileHandle(forWritingAtPath: doc)!; h.seekToEndOfFile(); h.write(Data("dois\n".utf8)); try! h.close() }
let ino0 = inode(doc), doc0 = docID(doc)
scenario("salvamento atômico como o Puga (temporário + rename)") {
    let tmp = root + "/.orka-save-1234.tmp"
    fm.createFile(atPath: tmp, contents: Data("tres\n".utf8))
    rename(tmp, doc)
}
print("   inode antes=\(ino0 ?? 0) depois=\(inode(doc) ?? 0); docID antes=\(doc0.map(String.init) ?? "–") depois=\(docID(doc).map(String.init) ?? "–")")
let ino1 = inode(doc), doc1 = docID(doc)
scenario("salvamento atômico do Foundation (Data.write .atomic)") { try! Data("quatro\n".utf8).write(to: URL(fileURLWithPath: doc), options: .atomic) }
print("   inode antes=\(ino1 ?? 0) depois=\(inode(doc) ?? 0); docID antes=\(doc1.map(String.init) ?? "–") depois=\(docID(doc).map(String.init) ?? "–")")
scenario("renomear na mesma pasta") { rename(doc, root + "/novo.txt") }
scenario("mover para subpasta") { rename(root + "/novo.txt", root + "/sub/novo.txt") }
scenario("trocar só maiúsculas (novo.txt → Novo.txt)") { rename(root + "/sub/novo.txt", root + "/sub/Novo.txt") }
scenario("criar nome em NFD (a + acento combinante)") { fm.createFile(atPath: root + "/a\u{0301}rvore.md", contents: nil) }
scenario("apagar arquivo") { unlink(root + "/sub/Novo.txt") }
scenario("criar pasta com conteúdo") {
    try! fm.createDirectory(atPath: root + "/pasta/interna", withIntermediateDirectories: true)
    fm.createFile(atPath: root + "/pasta/interna/x.rs", contents: nil)
}
scenario("renomear pasta com conteúdo") { rename(root + "/pasta", root + "/pasta2") }
scenario("apagar pasta com conteúdo") { try! fm.removeItem(atPath: root + "/pasta2") }
scenario("link simbólico para fora") { symlink("/etc", root + "/fora") }

func storm(_ title: String, slow: Double = 0) {
    let dir = root + "/storm"
    r.lock.lock(); r.callbacks = 0; r.slowFirst = slow; r.lock.unlock()
    let t0 = Date()
    try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for i in 0..<50_000 { let fd = open(dir + "/f\(i)", O_CREAT | O_WRONLY, 0o644); close(fd) }
    try! fm.removeItem(atPath: dir)
    let tOps = Date().timeIntervalSince(t0)
    settle(r, quiet: 1.0, max: 60)
    let tAll = Date().timeIntervalSince(t0)
    let evs = r.take()
    let must = evs.filter { $0.flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
    let dropped = evs.filter { $0.flags & UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped) != 0 }
    print(String(format: "\n── %@: operações %.2f s, até ficar quieto %.2f s; %d eventos em %d entregas; MustScanSubDirs=%d; perdas (User/KernelDropped)=%d",
                 title, tOps, tAll, evs.count, r.callbacks, must.count, dropped.count))
    for e in (must + dropped).prefix(4) { print("   \(e.path.hasPrefix(root) ? "." + e.path.dropFirst(root.count) : e.path) [\(flagNames(e.flags))]") }
}
storm("enxurrada: criar e apagar 50 mil arquivos (por item, consumidor normal)")
storm("enxurrada com consumidor lento (5 s parado na primeira entrega)", slow: 5)
stop(stream)
let rf = Recorder()
let rSave = r
_ = rSave
do {
    let s2 = makeStream(root, rf, fileEvents: false, queue: q)
    Thread.sleep(forTimeInterval: 0.3)
    let dir = root + "/storm"
    let t0 = Date()
    try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for i in 0..<50_000 { let fd = open(dir + "/f\(i)", O_CREAT | O_WRONLY, 0o644); close(fd) }
    try! fm.removeItem(atPath: dir)
    settle(rf, quiet: 1.0, max: 60)
    let evs = rf.take()
    print(String(format: "\n── enxurrada, fluxo por pasta (sem FileEvents): %.2f s; %d eventos em %d entregas; caminhos distintos: %d",
                 Date().timeIntervalSince(t0), evs.count, rf.callbacks, Set(evs.map(\.path)).count))
    stop(s2)
}

// Latência: 20 criações espaçadas, com latência 0 e 0,05 s (ambas com NoDefer).
for lat in [0.0, 0.05, 0.3] {
    let rl = Recorder()
    let s = makeStream(root, rl, latency: lat, queue: q)
    Thread.sleep(forTimeInterval: 0.3)
    _ = rl.take()
    var delays: [Double] = []
    for i in 0..<20 {
        let t = DispatchTime.now().uptimeNanoseconds
        fm.createFile(atPath: root + "/lat\(i)", contents: nil)
        var got: UInt64 = 0
        let deadline = Date().addingTimeInterval(2)
        while got == 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
            rl.lock.lock(); got = rl.evs.first(where: { $0.path.hasSuffix("/lat\(i)") })?.t ?? 0; rl.lock.unlock()
        }
        if got > 0 { delays.append(Double(got - t) / 1e6) }
        Thread.sleep(forTimeInterval: 0.15)
        _ = rl.take()
    }
    let s2 = delays.sorted()
    print(String(format: "\nlatência (latency=%.2f s, NoDefer): %d de 20 recebidos; p50 %.1f ms, máx %.1f ms", lat, delays.count, s2.isEmpty ? -1 : s2[s2.count / 2], s2.last ?? -1))
    stop(s)
}

// Raiz renomeada e apagada (WatchRoot).
let rr = Recorder()
stream = makeStream(root, rr, queue: q)
Thread.sleep(forTimeInterval: 0.3)
_ = rr.take()
rename(root, work + "/root-movida")
settle(rr)
for e in rr.take() { print("\n── raiz renomeada: \(e.path) [\(flagNames(e.flags))] id=\(e.id)") }
try! fm.removeItem(atPath: work + "/root-movida")
settle(rr)
let after = rr.take()
print("── raiz apagada (já renomeada): \(after.count) eventos \(after.map { flagNames($0.flags) })")
try! fm.createDirectory(atPath: root, withIntermediateDirectories: true)
settle(rr)
print("── pasta recriada no mesmo caminho: \(rr.take().map { "\($0.path) [\(flagNames($0.flags))]" })")
stop(stream)
try? fm.removeItem(atPath: work)
print("\nfim")
