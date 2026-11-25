// Bloco 8, P0: listagem de pastas no Swift e pela fronteira com o Rust (código descartável).
// Uso: listing <pasta-base> [<árvore-real>...]   (cache quente; 1ª execução descartada)
import Foundation

let runs = 9

func stats(_ v: [Double]) -> String {
    let s = v.sorted()
    return String(format: "mediana %8.2f ms  mín %8.2f  máx %8.2f", s[s.count / 2], s[0], s[s.count - 1])
}

func time<T>(_ f: () -> T) -> ([Double], T) {
    var last = f()
    var v: [Double] = []
    for _ in 0..<runs {
        let t = DispatchTime.now().uptimeNanoseconds
        last = f()
        v.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
    }
    return (v, last)
}

struct Entry {
    var name: String
    var kind: UInt8
    var id: UInt64
}

/// Rust (getattrlistbulk) → bytes → [Entry] no Swift.
func rustList(_ path: String) -> [Entry] {
    var len = 0
    var err: Int32 = 0
    guard let p = p0_list_packed(path, &len, &err) else { fatalError("errno \(err)") }
    defer { p0_free(p, len) }
    let buf = UnsafeRawBufferPointer(start: p, count: len)
    let n = Int(buf.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
    var out: [Entry] = []
    out.reserveCapacity(n)
    var at = 4
    for _ in 0..<n {
        let kind = buf[at]
        let id = buf.loadUnaligned(fromByteOffset: at + 1, as: UInt64.self)
        let nlen = Int(buf.loadUnaligned(fromByteOffset: at + 25, as: UInt32.self))
        let name = String(decoding: UnsafeRawBufferPointer(rebasing: buf[(at + 29)..<(at + 29 + nlen)]), as: UTF8.self)
        out.append(Entry(name: name, kind: kind, id: id))
        at += 29 + nlen
    }
    return out
}

let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileResourceIdentifierKey]

func swiftList(_ path: String) -> [Entry] {
    let urls = try! FileManager.default.contentsOfDirectory(
        at: URL(fileURLWithPath: path, isDirectory: true), includingPropertiesForKeys: keys, options: [])
    return urls.map { u in
        let v = try? u.resourceValues(forKeys: Set(keys))
        let kind: UInt8 = v == nil ? 4 : (v!.isSymbolicLink == true ? 2 : (v!.isDirectory == true ? 1 : 0))
        return Entry(name: u.lastPathComponent, kind: kind, id: 0)
    }
}

func swiftWalk(_ path: String) -> (Int, Int) {
    let e = FileManager.default.enumerator(
        at: URL(fileURLWithPath: path, isDirectory: true), includingPropertiesForKeys: [.isDirectoryKey],
        options: [], errorHandler: { _, _ in true })!
    var dirs = 1, entries = 0
    for case let u as URL in e {
        entries += 1
        if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { dirs += 1 }
    }
    return (dirs, entries)
}

let args = CommandLine.arguments
let base = args[1]
let flat = base + "/flat"
print("== pasta com 100 mil entradas")
var (v, n) = time { try! FileManager.default.contentsOfDirectory(atPath: flat).count }
print("FileManager só nomes (atPath)      \(stats(v))  [\(n)]")
(v, n) = time { swiftList(flat).count }
print("FileManager URLs + tipo            \(stats(v))  [\(n)]")
(v, n) = time { rustList(flat).count }
print("Rust bulk → bytes → [Entry] Swift  \(stats(v))  [\(n)]")

let names = rustList(flat).map(\.name)
(v, _) = time { names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.count }
print("ordenar 100 mil (localizedStandard) \(stats(v))")
let finder = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
let bytes = names.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
let diff = zip(finder, bytes).filter { $0 != $1 }.count
print("posições diferentes entre ordem do Finder e ordem de bytes: \(diff) de \(names.count)")
print("exemplo Finder: \(finder.prefix(6).joined(separator: " | "))")
print("exemplo bytes:  \(bytes.prefix(6).joined(separator: " | "))")

// Ordenação de uma pasta típica (até 200 entradas) — o caso comum ao expandir.
let small = Array(names.prefix(200))
(v, _) = time { small.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.count }
print("ordenar 200 nomes                  \(stats(v))")

print("== percurso completo (FileManager.enumerator)")
for p in [base + "/tree"] + args.dropFirst(2) {
    let (v, r) = time { swiftWalk(p) }
    print("\(p.split(separator: "/").suffix(2).joined(separator: "/")): \(stats(v))  [pastas, entradas = \(r)]")
}

print("== caminho completo para expandir uma pasta (Rust → bytes → Swift → ordem do Finder)")
for p in [base + "/flat10k", base + "/tree/mod3/sub7/leaf11", flat] {
    let (v, n) = time { () -> Int in
        let entries = rustList(p)
        let sorted = (entries.map { $0.name as NSString } as NSArray).sortedArray(using: #selector(NSString.localizedStandardCompare(_:)))
        return sorted.count
    }
    print("\(p.split(separator: "/").last!): \(stats(v))  [\(n)]")
}
