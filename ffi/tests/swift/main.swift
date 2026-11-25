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

// ═════ E3 (bloco 2): viewport e trechos pela fronteira ═════

let fields = Int(viewportLineFields())
check(fields == 6, "E3: campos por linha = \(fields)")

/// Linhas de um viewport como Strings, com os metadados de cada uma.
func lines(of v: ViewportData) -> [(text: String, byteLen: UInt64, utf16Len: UInt64, truncated: Bool)] {
    let count = v.lines.count / fields
    return (0..<count).map { i in
        let m = Array(v.lines[(i * fields)..<((i + 1) * fields)])
        let bytes = v.text.subdata(in: Int(m[0])..<Int(m[0] + m[1]))
        return (String(decoding: bytes, as: UTF8.self), m[2], m[3], m[4] == 1)
    }
}

/// Linhas esperadas: divide os bytes UTF-8 em "\n" e tira o "\r" que precede o "\n".
/// (Pelos bytes: no Swift, "\r\n" é um único Character e não seria dividido.)
func expectedLines(_ s: String) -> [String] {
    let parts = Array(s.utf8).split(separator: 0x0A, omittingEmptySubsequences: false).map(Array.init)
    return parts.enumerated().map { i, p in
        let bytes = i + 1 < parts.count && p.last == 0x0D ? Array(p.dropLast()) : p
        return String(decoding: bytes, as: UTF8.self)
    }
}

let viewportCases: [(String, String)] = [
    ("LF", "linha 1\nlinha 2\n"),
    ("CRLF", "linha 1\r\nlinha 2\r\n"),
    ("misto e CR isolado", "a\nb\r\nc\rd"),
    ("emoji e multibyte", "ação 漢字 🎉 👨\u{200D}👩\u{200D}👧\r\n𐐀 e\u{301} 🇧🇷\n"),
    ("vazio", ""),
    ("sem quebra final", "sem quebra final"),
]
for (name, content) in viewportCases {
    // Bytes exatos: "\r\n" é um único Character no Swift, então o arquivo é escrito
    // a partir do UTF-8 da String, sem nenhuma conversão.
    let d = try! CoreDocument.open(path: write("vp-\(name).txt", Array(content.utf8)))
    let want = expectedLines(content)
    let v = try! d.viewport(first: 0, count: 1000, maxBytesPerLine: 1 << 20)
    let got = lines(of: v)
    check(d.displayLineCount() == UInt64(want.count) && v.totalLines == UInt64(want.count), "E3 \(name): \(want.count) linhas")
    check(got.map(\.text) == want, "E3 \(name): texto das linhas")
    check(zip(got, want).allSatisfy { g, w in g.byteLen == UInt64(w.utf8.count) && g.utf16Len == UInt64(w.utf16.count) && !g.truncated }, "E3 \(name): tamanhos em bytes e UTF-16")
    check(d.contents() == Data(content.utf8), "E3 \(name): documento intacto")
}

// Continuação de linhas truncadas (estratégia do E4): num trecho truncado, descarta o
// último Character (pode estar incompleto) e continua do fim do que foi mantido; se
// nada sobrar, pede de novo com limite maior. Nada pode ser perdido nem duplicado.
func readLine(_ d: CoreDocument, _ line: UInt64, chunk: UInt32) -> (pieces: [String], retries: Int) {
    var pieces: [String] = []
    var start: UInt64 = 0
    var limit = chunk
    var retries = 0
    while true {
        let s = try! d.lineSlice(line: line, start: start, maxBytes: limit)
        guard let text = String(data: s.text, encoding: .utf8) else {
            check(false, "E3: trecho não é UTF-8 válido em \(start)")
            return (pieces, retries)
        }
        if !s.truncated {
            pieces.append(text)
            return (pieces, retries)
        }
        let kept = String(text.dropLast())
        if kept.isEmpty {
            limit *= 2
            retries += 1
            continue
        }
        pieces.append(kept)
        start += UInt64(kept.utf8.count)
        limit = chunk
    }
}

let clusterUnits = [
    "abc ", "ação ", "漢字 ", "🎉", "👨\u{200D}👩\u{200D}👧", "👍\u{1F3FD}", "🇧🇷🇵🇹", "e\u{301}",
    "\u{1100}\u{1161}\u{11A8}",       // hangul por jamos (fora da heurística do núcleo)
    "\u{0915}\u{094D}\u{0937}",        // conjunto devanágari क्ष
    "𐐀", "\r",
]
var longLine = ""
var i = 0
while longLine.unicodeScalars.count < 100_000 {
    longLine += clusterUnits[i % clusterUnits.count]
    i += 1
}
let longDoc = try! CoreDocument.open(path: write("longa.txt", Array("antes\n\(longLine)\ndepois\n".utf8)))
let vLong = lines(of: try! longDoc.viewport(first: 0, count: 4, maxBytesPerLine: 4096))
check(vLong.count == 4 && vLong[1].truncated, "E3 linha longa: viewport entrega trecho truncado")
check(vLong[1].byteLen == UInt64(longLine.utf8.count) && vLong[1].utf16Len == UInt64(longLine.utf16.count), "E3 linha longa: totais em bytes e UTF-16 (\(longLine.unicodeScalars.count) escalares)")
for chunk: UInt32 in [7, 13, 64, 4096] {
    let (pieces, retries) = readLine(longDoc, 1, chunk: chunk)
    let rebuilt = pieces.joined()
    check(rebuilt.utf8.elementsEqual(longLine.utf8), "E3 continuação com trechos de \(chunk) bytes: \(pieces.count) trechos, nada perdido nem duplicado")
    // Cada corte cai numa fronteira de Character da linha original.
    var offset = longLine.utf8.startIndex
    var aligned = true
    for p in pieces.dropLast() {
        offset = longLine.utf8.index(offset, offsetBy: p.utf8.count)
        if offset.samePosition(in: longLine) == nil { aligned = false }
    }
    check(aligned, "E3 continuação com trechos de \(chunk) bytes: todos os cortes em fronteira de Character (\(retries) repetições com limite maior)")
}

// Erros tipados. O segundo byte de "ç" não é limite de caractere.
let midOfChar = UInt64(longLine.utf8.distance(from: longLine.utf8.startIndex, to: longLine.utf8.firstIndex(of: 0xA7)!))
do {
    _ = try longDoc.lineSlice(line: 1, start: midOfChar, maxBytes: 10)
    check(false, "E3 erro: BadOffset")
} catch ViewportFailure.BadOffset(let line, let offset) {
    check(line == 1 && offset == midOfChar, "E3 erro: BadOffset(linha \(line), offset \(offset))")
} catch {
    check(false, "E3 erro: tipo inesperado \(error)")
}
do {
    _ = try longDoc.viewport(first: 99, count: 1, maxBytesPerLine: 10)
    check(false, "E3 erro: LineOutOfRange")
} catch ViewportFailure.LineOutOfRange(let line, let total) {
    check(line == 99 && total == 4, "E3 erro: LineOutOfRange(linha \(line), total \(total))")
} catch {
    check(false, "E3 erro: tipo inesperado \(error)")
}

// ═════ E2 (bloco 3): edição, seleção, desfazer e conversões pela fronteira ═════

/// Offsets (UTF-16 → UTF-8) dos limites de escalar de `s`, mais o fim.
func scalarBoundaries(_ s: String) -> [(u16: Int, u8: Int)] {
    var out: [(Int, Int)] = []
    var u16 = 0, u8 = 0
    for sc in s.unicodeScalars {
        out.append((u16, u8))
        u16 += sc.utf16.count
        u8 += sc.utf8.count
    }
    out.append((u16, u8))
    return out
}

func editFailure(_ body: () throws -> Void) -> EditFailure? {
    do { try body(); return nil } catch let e as EditFailure { return e } catch { return nil }
}

let e2Text = "a😀b\r\nç한글\u{1100}\u{1161}\u{11A8}e\u{301}👨\u{200D}👩\u{200D}👧\n𐐀\r\n漢\n"
let e2Doc = try! CoreDocument.open(path: write("e2.txt", Array(e2Text.utf8)))

// Conversões nos três modos, contra a referência do Swift, em todos os índices.
let bounds = scalarBoundaries(e2Text)
let u16Len = e2Text.utf16.count
var convOK = true
for i in 0...(u16Len + 1) {
    if i > u16Len {
        if editFailure({ _ = try e2Doc.byteOfUtf16(index: UInt64(i), rounding: .down) }) != .OutOfBounds(offset: UInt64(i), len: UInt64(u16Len)) { convOK = false }
        continue
    }
    if let exact = bounds.first(where: { $0.u16 == i }) {
        let b = UInt64(exact.u8)
        if (try? e2Doc.byteOfUtf16(index: UInt64(i), rounding: .strict)) != b || e2Doc.utf16OfByte(byte: b) != UInt64(i) { convOK = false }
    } else {
        let lower = bounds.last(where: { $0.u16 < i })!, upper = bounds.first(where: { $0.u16 > i })!
        if (try? e2Doc.byteOfUtf16(index: UInt64(i), rounding: .down)) != UInt64(lower.u8) { convOK = false }
        if (try? e2Doc.byteOfUtf16(index: UInt64(i), rounding: .up)) != UInt64(upper.u8) { convOK = false }
        if editFailure({ _ = try e2Doc.byteOfUtf16(index: UInt64(i), rounding: .strict) }) != .InsideSurrogatePair(index: UInt64(i)) { convOK = false }
    }
}
check(convOK, "E2 conversões UTF-16 ↔ bytes: todos os \(u16Len + 2) índices nos três modos (emoji, ZWJ, hangul, 𐐀, CRLF)")

// Índices dentro de pares de surrogates: edição recusada, nada muda.
let insidePair = UInt64(2) // "a" + meio de "😀"
let before = (e2Doc.contents(), e2Doc.revision(), e2Doc.selectionUtf16())
check(editFailure({ _ = try e2Doc.editUtf16(start: insidePair, end: insidePair, text: "x") }) == .InsideSurrogatePair(index: insidePair), "E2 edição UTF-16 com início no meio de um par: recusada")
check(editFailure({ _ = try e2Doc.editUtf16(start: 0, end: insidePair, text: "x") }) == .InsideSurrogatePair(index: insidePair), "E2 edição UTF-16 com fim no meio de um par: recusada")
check(editFailure({ try e2Doc.setSelectionUtf16(anchor: insidePair, head: 0, rounding: .strict) }) == .InsideSurrogatePair(index: insidePair), "E2 seleção UTF-16 estrita no meio de um par: recusada")
check(editFailure({ _ = try e2Doc.edit(start: 1, end: 3, text: "x") }) == .NotCharBoundary(offset: 3), "E2 edição em bytes no meio do 😀: NotCharBoundary")
check(editFailure({ _ = try e2Doc.edit(start: 5, end: 2, text: "x") }) == .InvalidRange(start: 5, end: 2), "E2 intervalo invertido: InvalidRange")
check(editFailure({ _ = try e2Doc.edit(start: 0, end: 9999, text: "x") }) == .OutOfBounds(offset: 9999, len: UInt64(e2Text.utf8.count)), "E2 fora do texto: OutOfBounds")
check((e2Doc.contents(), e2Doc.revision(), e2Doc.selectionUtf16()) == before, "E2 operações inválidas: conteúdo, revisão e seleção inalterados")
try! e2Doc.setSelectionUtf16(anchor: insidePair, head: insidePair, rounding: .down)
check(e2Doc.selectionUtf16() == SelectionData(anchor: 1, head: 1), "E2 seleção UTF-16 arredondada para baixo no meio de um par")

// Seleção invertida (âncora depois da cabeça) e substituição.
try! e2Doc.setSelectionUtf16(anchor: 4, head: 1, rounding: .strict) // "😀b" de trás para a frente
check(e2Doc.selectionUtf16() == SelectionData(anchor: 4, head: 1) && e2Doc.selection() == SelectionData(anchor: 6, head: 1), "E2 seleção invertida preservada (UTF-16 4→1, bytes 6→1)")
let rep = try! e2Doc.replaceSelection(text: "漢")
check(String(decoding: e2Doc.contents(), as: UTF8.self) == "a漢\r\n" + e2Text.dropFirst(4) && rep.start == 1 && rep.removedLen == 5 && rep.insertedLen == 3, "E2 substituição da seleção invertida")
check(e2Doc.selectionUtf16() == SelectionData(anchor: 2, head: 2), "E2 cursor depois do texto inserido")
check(e2Doc.isModified() && e2Doc.canUndo() && !e2Doc.canRedo(), "E2 estado: modificado, pode desfazer")
let undone = e2Doc.undo()
check(undone?.count == 1 && e2Doc.contents() == Data(e2Text.utf8) && e2Doc.selectionUtf16() == SelectionData(anchor: 4, head: 1), "E2 desfazer: texto e seleção invertida restaurados")
check(!e2Doc.isModified() && e2Doc.canRedo(), "E2 desfazer até o estado aberto: não modificado")
check(e2Doc.redo()?.count == 1 && String(decoding: e2Doc.contents(), as: UTF8.self).hasPrefix("a漢"), "E2 refazer")
e2Doc.beginUndoGroup()
_ = try! e2Doc.editUtf16(start: 0, end: 0, text: "<")
_ = try! e2Doc.editUtf16(start: 1, end: 1, text: "\u{1100}\u{1161}")
e2Doc.endUndoGroup()
check(e2Doc.undo()?.count == 2 && String(decoding: e2Doc.contents(), as: UTF8.self).hasPrefix("a漢"), "E2 grupo de duas edições desfeito como uma unidade")
while e2Doc.undo() != nil {}
check(e2Doc.undo() == nil && e2Doc.contents() == Data(e2Text.utf8), "E2 desfazer tudo volta ao original; nada mais a desfazer")

// Diferencial: 3 mil operações em UTF-16 contra NSMutableString.
nonisolated(unsafe) var rngState: UInt64 = 0x9E3779B97F4A7C15
func rnd(_ n: Int) -> Int { rngState ^= rngState << 13; rngState ^= rngState >> 7; rngState ^= rngState << 17; return n == 0 ? 0 : Int(rngState % UInt64(n)) }
let pieces = ["a", "ç", "漢", "😀", "\r\n", "\n", "👨\u{200D}👩\u{200D}👧", "", "e\u{301}", "\u{1100}\u{1161}\u{11A8}", "\u{0915}\u{094D}\u{0937}", "𐐀", "\r"]
let diffDoc = try! CoreDocument.open(path: write("e2-dif.txt", Array(e2Text.utf8)))
var states = [e2Text]
var position = 0
var diffOK = true
for step in 0..<3000 {
    var model = states[position]
    let r = rnd(100)
    if r < 70 {
        let b = scalarBoundaries(model)
        let x = b[rnd(b.count)].u16, y = b[rnd(b.count)].u16
        let (s, e) = (min(x, y), max(x, y))
        let piece = pieces[rnd(pieces.count)]
        let out = try! diffDoc.editUtf16(start: UInt64(s), end: UInt64(e), text: piece)
        let ns = NSMutableString(string: model)
        ns.replaceCharacters(in: NSRange(location: s, length: e - s), with: piece)
        model = ns as String
        states.removeSubrange((position + 1)...)
        states.append(model)
        position += 1
        if diffDoc.selectionUtf16() != SelectionData(anchor: UInt64(s + piece.utf16.count), head: UInt64(s + piece.utf16.count)) || out.insertedLen != UInt64(piece.utf8.count) { diffOK = false; print("     passo \(step): seleção ou resultado"); break }
    } else if r < 85 {
        let got = diffDoc.undo()
        if position > 0 { position -= 1; if got == nil { diffOK = false; break } } else if got != nil { diffOK = false; break }
    } else {
        let got = diffDoc.redo()
        if position + 1 < states.count { position += 1; if got == nil { diffOK = false; break } } else if got != nil { diffOK = false; break }
    }
    if diffDoc.contents() != Data(states[position].utf8) || diffDoc.utf16Length() != UInt64(states[position].utf16.count) {
        diffOK = false
        print("     passo \(step): conteúdo diverge")
        break
    }
}
check(diffOK, "E2 diferencial: 3 mil operações UTF-16 (edições, desfazer, refazer) idênticas a NSMutableString, com ZWJ, combinantes, hangul, devanágari, CJK, CRLF")

// D1 (bloco 4): documento novo, sem arquivo.
let untitled = CoreDocument.newUntitled()
check(untitled.isUntitled() && untitled.contents().isEmpty && !untitled.isModified() && untitled.summary().name.isEmpty, "D1 documento novo: vazio, sem arquivo, sem alterações")
_ = try! untitled.replaceSelection(text: "novo ç\n")
check(saveFailure { try untitled.save() } == .Untitled && untitled.isModified() && untitled.contents() == Data("novo ç\n".utf8), "D1 salvar sem arquivo: recusado com Untitled, texto intacto")
let untitledPath = FileManager.default.temporaryDirectory.appendingPathComponent("orka-d1-\(ProcessInfo.processInfo.processIdentifier).txt").path
_ = try! untitled.saveAs(path: untitledPath)
check(!untitled.isUntitled() && !untitled.isModified() && FileManager.default.contents(atPath: untitledPath) == Data("novo ç\n".utf8), "D1 Salvar como dá um arquivo ao documento novo")
try? FileManager.default.removeItem(atPath: untitledPath)

// D2 (bloco 4): cópia de recuperação e situação do disco, pela fronteira.
let recDir = FileManager.default.temporaryDirectory.appendingPathComponent("orka-d2-\(ProcessInfo.processInfo.processIdentifier)").path
try? FileManager.default.removeItem(atPath: recDir)
let recDoc = CoreDocument.newUntitled()
_ = try! recDoc.replaceSelection(text: "recuperar 🙂\r\n")
let copy = recDoc.recoveryCopy()
_ = try! recDoc.replaceSelection(text: "depois")
let recWritten: Bool = { do { try copy.write(dir: recDir, id: "abc-1", label: "Sem título 3"); return true } catch { return false } }()
let recPath = recDir + "/abc-1." + recoveryFileExtension()
let recovered = try? readRecoveryFile(path: recPath)
check(recWritten && recovered?.document.contents() == Data("recuperar 🙂\r\n".utf8) && recovered?.untitled == true && recovered?.label == "Sem título 3" && recovered?.document.isModified() == true,
      "D2 cópia instantânea gravada e lida pela fronteira, byte a byte, não salva")
let perms = (try? FileManager.default.attributesOfItem(atPath: recDir)[.posixPermissions] as? Int) ?? -1
check(perms == 0o700, "D2 pasta de recuperação 0700")
var injected: [RecoveryFailure?] = []
for fault in [InjectedRecoveryFault.noSpace, .writeFails, .renameFails] {
    do { try recDoc.recoveryCopy().writeWithInjectedFault(dir: recDir, id: "abc-1", label: "", fault: fault); injected.append(nil) } catch let e as RecoveryFailure { injected.append(e) } catch { injected.append(nil) }
}
check(injected.first == .NoSpace && injected.allSatisfy { $0 != nil } && (try? readRecoveryFile(path: recPath))?.document.contents() == Data("recuperar 🙂\r\n".utf8),
      "D2 falhas na gravação (disco cheio, escrita, troca): erro tipado, cópia anterior intacta")
try! Data("lixo".utf8).write(to: URL(fileURLWithPath: recDir + "/xyz." + recoveryFileExtension()))
let corruptResult: RecoveryFailure? = { do { _ = try readRecoveryFile(path: recDir + "/xyz." + recoveryFileExtension()); return nil } catch let e as RecoveryFailure { return e } catch { return nil } }()
if case .Corrupt = corruptResult { check(true, "D2 cópia danificada: Corrupt") } else { check(false, "D2 cópia danificada: Corrupt") }
check(isRecoveryTempName(name: ".abc-1.1-2-3.tmp") && !isRecoveryTempName(name: "abc-1.orkarec"), "D2 temporários reconhecidos pelo nome")
let diskPath = recDir + "/disco.txt"
try! Data("um\n".utf8).write(to: URL(fileURLWithPath: diskPath))
let diskDoc = try! CoreDocument.open(path: diskPath)
let s1 = diskDoc.diskStatus()
try! Data("dois\n".utf8).write(to: URL(fileURLWithPath: diskPath))
let s2 = diskDoc.diskStatus()
try! FileManager.default.removeItem(atPath: diskPath)
let s3 = diskDoc.diskStatus()
if case .modified = s2 { check(s1 == .unchanged && s3 == .missing, "D2 situação do disco: sem mudança, alterado, apagado") } else { check(false, "D2 situação do disco: sem mudança, alterado, apagado") }
try? FileManager.default.removeItem(atPath: recDir)

// D3 (bloco 4): busca numa cópia instantânea, substituir tudo e desfazer, pela fronteira.
let sDoc = CoreDocument.newUntitled()
_ = try! sDoc.replaceSelection(text: "Ação e ação\r\n日本 🙂 AÇÃO")
let sCopy = sDoc.searchCopy()
let sq = SearchQueryData(needle: "ação", caseSensitive: false, wholeWord: true)
let sAll = try! sCopy.findAll(query: sq, limit: 100)
let sPairs: [UInt64] = stride(from: 0, to: sAll.ranges.count, by: 8).map { i in sAll.ranges[i..<(i + 8)].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
check(sAll.total == 3 && sPairs == [0, 6, 9, 15, 29, 35] && sAll.revision == sDoc.revision(), "D3 busca sem diferenciar maiúsculas, palavra inteira: pares início/fim em bytes, empacotados")
let sNext = try! sCopy.findNext(query: sq, from: 1, backwards: false, wrap: true)
let sPrev = try! sCopy.findNext(query: sq, from: 0, backwards: true, wrap: true)
check(sNext == ByteRange(start: 9, end: 15) && sPrev == ByteRange(start: 29, end: 35), "D3 próxima e anterior (com volta)")
let sOriginal = sDoc.contents()
let sOut = try! sDoc.replaceRanges(ranges: sAll.ranges, text: "x", expectedRevision: sAll.revision)
check(sOut.count == 3 && sDoc.contents() == Data("x e x\r\n日本 🙂 x".utf8) && sOut.edit?.start == 0 && sOut.edit?.removedLen == 35 && sOut.edit?.insertedLen == 20, "D3 substituir tudo, descrito como um único trecho")
_ = sDoc.undo()
check(sDoc.contents() == sOriginal, "D3 um desfazer devolve os bytes originais")
let stale: ReplaceFailure? = { do { _ = try sDoc.replaceRanges(ranges: sAll.ranges, text: "y", expectedRevision: sAll.revision); return nil } catch let e as ReplaceFailure { return e } catch { return nil } }()
if case .StaleRevision = stale { check(sDoc.contents() == sOriginal, "D3 revisão antiga: recusado, nada muda") } else { check(false, "D3 revisão antiga: recusado, nada muda") }
sCopy.cancel()
let cancelled: SearchFailure? = { do { _ = try sCopy.findAll(query: sq, limit: 1); return nil } catch let e as SearchFailure { return e } catch { return nil } }()
check(cancelled == .Cancelled, "D3 busca cancelada")

// D4 (bloco 4): indentação pela fronteira.
let iDoc = CoreDocument.newUntitled()
_ = try! iDoc.replaceSelection(text: "a {\n  b\n  c\n}\n")
check(iDoc.detectIndentation() == IndentationData(useTabs: false, width: 2), "D4 detecção: 2 espaços")
try! iDoc.setSelection(anchor: 4, head: 9)
check(iDoc.selectedLines() == LineSpan(first: 1, last: 2), "D4 linhas abrangidas pela seleção")
let iOut = iDoc.indentLines(first: 1, last: 2, outdent: false, style: IndentationData(useTabs: false, width: 2))
check(iOut.count == 2 && iDoc.contents() == Data("a {\n    b\n    c\n}\n".utf8) && iDoc.selection() == SelectionData(anchor: 4, head: 15), "D4 indentar o bloco: linhas inteiras selecionadas")
_ = iDoc.undo()
check(iDoc.contents() == Data("a {\n  b\n  c\n}\n".utf8), "D4 um desfazer")
try! iDoc.setSelection(anchor: 6, head: 6)
check(iDoc.leadingIndentation() == "  ", "D4 indentação até o cursor")

// Bloco 6 (S1): destaque de sintaxe pela fronteira. O parse roda numa fila de fundo;
// a thread principal só pede, aceita e converte.
let hDoc = CoreDocument.newUntitled()
_ = try! hDoc.replaceSelection(text: "fn main() {\n    let s = \"olá 🙂\";\n}\n")
check(hDoc.enableSyntax(fileName: "notas.txt") == nil && hDoc.highlightMode() == nil, "B6 sem linguagem conhecida: sem destaque")
let worker = hDoc.enableSyntax(fileName: "main.rs")!
check(hDoc.highlightMode() == .complete, "B6 .rs: destaque ligado, modo completo")
func quads(_ d: Data) -> [[UInt32]] {
    let v = d.withUnsafeBytes { raw in stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self).littleEndian } }
    return stride(from: 0, to: v.count, by: 4).map { Array(v[$0..<$0 + 4]) }
}
let job = hDoc.syntaxRequest(firstLine: 0, lineCount: 100, marginLines: 0)!
let bg = DispatchQueue(label: "puga.sintaxe.teste")
var outcome: SyntaxOutcome?
bg.sync { outcome = worker.process(job: job) }
check(outcome != nil && outcome!.revision() == job.revision() && outcome!.mode() == .complete, "B6 processado na fila de fundo, mesma revisão")
check(hDoc.acceptSyntax(outcome: outcome!), "B6 resultado aceito na thread principal")
check(!hDoc.acceptSyntax(outcome: outcome!), "B6 o mesmo resultado não é aplicado duas vezes")
let q = quads(hDoc.syntaxLines(firstLine: 0, count: 3, maxBytes: 4096))
check(q.contains([0, 0, 2, 2]), "B6 'fn' na linha 0: palavra-chave (UTF-16)")
// "olá 🙂" entre aspas: colunas UTF-16 (o emoji conta 2).
let line1 = Array("    let s = \"olá 🙂\";".utf16)
let open16 = UInt32(line1.firstIndex(of: 34)!)
check(q.contains { $0[0] == 1 && $0[1] <= open16 && $0[1] + $0[2] >= open16 + 8 && $0[3] == 3 }, "B6 string com acento e emoji: colunas UTF-16")
// Edição depois do pedido: resultado antigo deslocado; pedido novo supera o anterior.
let old = hDoc.syntaxRequest(firstLine: 0, lineCount: 100, marginLines: 0)!
_ = try! hDoc.edit(start: 0, end: 0, text: "// c\n")
let new = hDoc.syntaxRequest(firstLine: 0, lineCount: 100, marginLines: 0)!
var r1: SyntaxOutcome?
var r2: SyntaxOutcome?
bg.sync { r1 = worker.process(job: old); r2 = worker.process(job: new) }
check(r1 == nil, "B6 pedido superado agrupado (sem reparse)")
check(r2 != nil && hDoc.acceptSyntax(outcome: r2!) && quads(hDoc.syntaxLines(firstLine: 0, count: 1, maxBytes: 4096)) == [[0, 0, 4, 1]], "B6 pedido novo: comentário na linha nova")
check(quads(hDoc.syntaxRuns(line: 1, from: 3, to: 7)) == [[1, 0, 4, 8]], "B6 segmento de linha ('main', função): colunas relativas ao segmento")

// Complemento do S1: arquivo acima de 4,1 MiB → modo janela; pedido por bytes.
let bigLine = "let x: u32 = 1; // comentário\n"
let wDoc = CoreDocument.newUntitled()
_ = try! wDoc.replaceSelection(text: "fn f() {\n" + String(repeating: bigLine, count: (5 << 20) / bigLine.utf8.count) + "}\n")
let wWorker = wDoc.enableSyntax(fileName: "grande.rs")!
var wOut: SyntaxOutcome?
let wJob = wDoc.syntaxRequest(firstLine: 80_000, lineCount: 40, marginLines: 10)!
bg.sync { wOut = wWorker.process(job: wJob) }
check(wOut?.mode() == .windowTooLarge && wOut?.retryAfterMillis() == nil && wDoc.acceptSyntax(outcome: wOut!) && wDoc.highlightMode() == .windowTooLarge, "B6 5 MiB: modo janela por tamanho")
check(quads(wDoc.syntaxLines(firstLine: 80_000, count: 40, maxBytes: 4096)).contains([80_010, 0, 3, 2]), "B6 modo janela: 'let' com estilo no viewport")
let mid = UInt64(9 + 79_999 * bigLine.utf8.count) // início da linha 80 000 (a linha 0 é "fn f() {")
let bJob = wDoc.syntaxRequestBytes(viewportStart: mid, viewportEnd: mid + 100, rangeStart: mid, rangeEnd: mid + 100)!
bg.sync { wOut = wWorker.process(job: bJob) }
check(wOut != nil && wDoc.acceptSyntax(outcome: wOut!) && quads(wDoc.syntaxRuns(line: 80_000, from: 0, to: 3)) == [[80_000, 0, 3, 2]], "B6 pedido por bytes e segmento de linha no modo janela")

// Bloco 7 (N2): símbolos do documento pela fronteira, pela fila de fundo.
let sDoc7 = CoreDocument.newUntitled()
let sText7 = "struct Ponto { x: f64 }\nimpl Ponto {\n    fn ação(&self) {}\n}\nmod m { pub fn f() {} }\n"
_ = try! sDoc7.replaceSelection(text: sText7)
let sWorker7 = sDoc7.enableSyntax(fileName: "a.rs")!
let sLen7 = UInt64(sText7.utf8.count)
let sJob7 = sDoc7.symbolsRequest(viewportStart: 0, viewportEnd: sLen7, rangeStart: 0, rangeEnd: sLen7)!
var sOut7: SyntaxOutcome?
bg.sync { sOut7 = sWorker7.process(job: sJob7) }
check(sOut7 != nil && sOut7!.symbolsRequested() && sOut7!.symbols() != nil, "B7 pedido de símbolos: resultado com a lista")
let sList7 = sOut7!.symbols()!
let sFields7 = Int(symbolEntryFields())
let sVals7: [UInt64] = sList7.entries.withUnsafeBytes { raw in stride(from: 0, to: raw.count, by: 8).map { raw.loadUnaligned(fromByteOffset: $0, as: UInt64.self).littleEndian } }
let sCount7 = sVals7.count / sFields7
let sLabels7 = Array(sList7.labels.utf8)
func sLabel7(_ i: Int) -> String {
    let o = Int(sVals7[i * sFields7 + 6]), n = Int(sVals7[i * sFields7 + 7])
    return String(decoding: sLabels7[o..<(o + n)], as: UTF8.self)
}
check(sCount7 == 5 && (0..<sCount7).map(sLabel7) == ["Ponto", "impl Ponto", "ação", "m", "f"], "B7 rótulos em ordem (\((0..<sCount7).map(sLabel7)))")
check((0..<sCount7).map { sVals7[$0 * sFields7] } == [3, 10, 2, 8, 1] && (0..<sCount7).map { sVals7[$0 * sFields7 + 1] } == [0, 0, 1, 0, 1], "B7 tipos e níveis")
let sNameStart7 = Int(sVals7[2 * sFields7 + 4]), sNameEnd7 = Int(sVals7[2 * sFields7 + 5])
check(String(decoding: Array(sText7.utf8)[sNameStart7..<sNameEnd7], as: UTF8.self) == "ação", "B7 posição do nome em bytes")
check(sDoc7.acceptSyntax(outcome: sOut7!), "B7 o pedido de símbolos também atualiza o destaque")
let sCommon7 = sDoc7.syntaxRequestBytes(viewportStart: 0, viewportEnd: sLen7, rangeStart: 0, rangeEnd: sLen7)!
var sOut7b: SyntaxOutcome?
bg.sync { sOut7b = sWorker7.process(job: sCommon7) }
check(sOut7b != nil && !sOut7b!.symbolsRequested() && sOut7b!.symbols() == nil, "B7 pedido comum não traz símbolos")

print("\nB5.13: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
