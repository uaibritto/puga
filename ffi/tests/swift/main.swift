// B5.13 — teste da fronteira Swift → Rust → Swift (bloco 1).
//
// Usa os bindings gerados pelo UniFFI contra a biblioteca compilada com a feature
// `fault-injection`. Confere: dados empacotados (caminho de ida, resumo e bytes de
// volta), erros tipados de abertura e de salvamento, e os três níveis de durabilidade.

import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ condition: Bool, _ what: String) {
    if condition {
        passes += 1
        print("ok   \(what)")
    } else {
        failures += 1
        print("FALHA \(what)")
    }
}

func openFailure(_ path: String) -> OpenFailure? {
    do {
        _ = try CoreDocument.open(path: path)
        return nil
    } catch let e as OpenFailure {
        return e
    } catch {
        return nil
    }
}

func saveFailure(_ body: () throws -> SaveOutcome) -> SaveFailure? {
    do {
        _ = try body()
        return nil
    } catch let e as SaveFailure {
        return e
    } catch {
        return nil
    }
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("orka-ffi-b513-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: root)
// Caminho com espaço e acentos: atravessa como String UTF-8.
let dir = root.appendingPathComponent("pasta com espaço e ação")
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }

func write(_ name: String, _ bytes: [UInt8]) -> String {
    let url = dir.appendingPathComponent(name)
    try! Data(bytes).write(to: url)
    return url.path
}

// ───── dados: ida (caminho) e volta (resumo + bytes) ─────
let original: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("ação\r\n漢字 🎉".utf8)
let path = write("documento ç.txt", original)
let doc = try! CoreDocument.open(path: path)
let s = doc.summary()
check(s.name == "documento ç.txt", "resumo: nome \(s.name)")
check(s.path.hasSuffix("pasta com espaço e ação/documento ç.txt"), "resumo: caminho \(s.path)")
check(s.sizeBytes == UInt64(original.count), "resumo: tamanho \(s.sizeBytes)")
check(s.lines == 2, "resumo: linhas \(s.lines)")
check(s.encoding == .utf8WithBom, "resumo: codificação \(s.encoding)")
check(s.lineEndings == .crlf, "resumo: fins de linha \(s.lineEndings)")
check(doc.contents() == Data(original), "bytes: conteúdo exato com BOM atravessa como Data")

// Volume maior: 10 MiB atravessando empacotado.
var big = [UInt8]()
big.reserveCapacity(10 << 20)
let line = Array("linha com acentuação e 漢字\n".utf8)
while big.count + line.count <= 10 << 20 { big += line }
let bigDoc = try! CoreDocument.open(path: write("grande.txt", big))
let t0 = Date()
let bigData = bigDoc.contents()
let elapsed = Date().timeIntervalSince(t0)
check(bigData == Data(big), "bytes: 10 MiB idênticos (\(String(format: "%.1f", elapsed * 1000)) ms)")

// ───── durabilidade: os três níveis atravessam ─────
let complete = try! doc.save()
check(complete.durability == .complete && complete.note == nil, "durabilidade: completa")
check((try! Data(contentsOf: URL(fileURLWithPath: path))) == Data(original), "salvar: bytes preservados")
let reduced = try! doc.saveWithInjectedFault(fault: .fullSyncUnsupported)
check(reduced.durability == .reduced && reduced.note?.contains("fsync") == true, "durabilidade: reduzida (\(reduced.note ?? "-"))")
let none = try! doc.saveWithInjectedFault(fault: .directorySyncFails)
check(none.durability == .noGuarantee && none.note?.contains("sem garantia") == true, "durabilidade: sem garantia (\(none.note ?? "-"))")
let again = try! doc.saveWithInjectedFault(fault: .none)
check(again.durability == .complete, "durabilidade: completa de novo depois das falhas")

// ───── erros tipados de abertura ─────
check(openFailure(dir.appendingPathComponent("não existe").path) == .NotFound, "abrir: NotFound")
check(openFailure(dir.path) == .IsDirectory, "abrir: IsDirectory")
check(openFailure(write("latin1.txt", [0x63, 0x61, 0x66, 0xE9])) == .InvalidUtf8(offset: 3), "abrir: InvalidUtf8(offset: 3)")
check(openFailure(write("utf16.txt", [0xFF, 0xFE, 0x61, 0x00])) == .UnsupportedEncoding(encoding: "UTF-16 LE"), "abrir: UnsupportedEncoding(UTF-16 LE)")
let locked = write("trancado.txt", Array("x".utf8))
try! fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
check(openFailure(locked) == .PermissionDenied, "abrir: PermissionDenied")
try! fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked)

// ───── erros tipados de salvamento ─────
let extPath = write("externo.txt", Array("versão A\n".utf8))
let extDoc = try! CoreDocument.open(path: extPath)
try! Data("versão B\n".utf8).write(to: URL(fileURLWithPath: extPath))
if case .ExternallyModified(let reason)? = saveFailure({ try extDoc.save() }) {
    check(true, "salvar: ExternallyModified (\(reason))")
} else {
    check(false, "salvar: ExternallyModified")
}
check((try! String(contentsOfFile: extPath, encoding: .utf8)) == "versão B\n", "salvar: alteração externa preservada")

let roDir = root.appendingPathComponent("somente leitura")
try! fm.createDirectory(at: roDir, withIntermediateDirectories: true)
let roPath = roDir.appendingPathComponent("f.txt").path
try! Data("x\n".utf8).write(to: URL(fileURLWithPath: roPath))
let roDoc = try! CoreDocument.open(path: roPath)
try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
check(saveFailure({ try roDoc.save() }) == .PermissionDenied(step: .createTemp), "salvar: PermissionDenied(createTemp)")
try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)

print("\nB5.13: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
