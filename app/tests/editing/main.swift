// E3 (bloco 3): edição na janela real — DocumentWindowController e TextViewport.

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-e3-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }

func write(_ name: String, _ bytes: [UInt8]) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data(bytes).write(to: url)
    return url
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor
func pump(_ seconds: Double = 0.02) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

let generalChangeCount = NSPasteboard.general.changeCount
let privateBoard = NSPasteboard(name: NSPasteboard.Name("orka-teste-\(ProcessInfo.processInfo.processIdentifier)"))

@MainActor
func openController(_ url: URL) -> (DocumentWindowController, TextViewport, EditorDocument) {
    let wc = DocumentWindowController()
    wc.open(url: url)
    let vp = wc.textView.viewport
    vp.pasteboard = privateBoard
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    pump()
    return (wc, vp, vp.document!)
}

/// Limites de Character (em bytes) de uma linha, mais o fim.
func characterBoundaries(_ s: String) -> [Int] {
    var out = [0]
    var i = s.startIndex
    while i < s.endIndex {
        i = s.index(after: i)
        out.append(s.utf8.distance(from: s.utf8.startIndex, to: i))
    }
    return out
}

func text(_ doc: EditorDocument) -> [UInt8] { Array(doc.contents) }

// ───── 1. Movimentos por Character (nunca dividem clusters) e entre linhas ─────
let line1 = "ação 👨\u{200D}👩\u{200D}👧 e\u{301} \u{1100}\u{1161}\u{11A8} \u{0915}\u{094D}\u{0937} 🇧🇷"
let content1 = line1 + "\r\nsegunda\n"
let (wc1, vp1, doc1) = openController(write("c.txt", Array(content1.utf8)))
vp1.applySelection(.caret(0))
var heads: [Int] = [0]
for _ in 0..<line1.count { vp1.moveRight(nil); heads.append(doc1.selection.head) }
check(heads == characterBoundaries(line1), "setas por Character na linha com ZWJ, combinante, hangul, devanágari e bandeira: \(heads.count - 1) passos")
vp1.moveRight(nil)
check(doc1.selection.head == line1.utf8.count + 2, "seta à direita no fim da linha pula o CRLF inteiro")
vp1.moveLeft(nil)
check(doc1.selection.head == line1.utf8.count, "seta à esquerda no início da linha volta ao fim da anterior")

// ───── 2. Digitar e apagar sem dividir clusters ─────
let afterFamily = characterBoundaries(line1)[6] // depois de "ação 👨‍👩‍👧" (6 Characters)
vp1.applySelection(.caret(afterFamily))
vp1.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
check(text(doc1) == Array((String(line1.prefix(6)) + "X" + String(line1.dropFirst(6)) + "\r\nsegunda\n").utf8), "digitar insere no cursor")
vp1.deleteBackward(nil)
check(text(doc1) == Array(content1.utf8), "apagar remove o caractere digitado")
vp1.deleteBackward(nil)
check(text(doc1) == Array((String(line1.prefix(5)) + String(line1.dropFirst(6)) + "\r\nsegunda\n").utf8), "apagar remove a família com ZWJ inteira")
let eIndex = characterBoundaries(String(line1.prefix(5)) + String(line1.dropFirst(6)))[7] // depois de "é" combinante
vp1.applySelection(.caret(eIndex))
let beforeE = text(doc1)
vp1.deleteBackward(nil)
check(beforeE.count - text(doc1).count == 3, "apagar remove 'e' + acento combinante juntos (3 bytes)")

// ───── 3. Palavras, Shift + setas, Home/End, ⌘A ─────
let (_, vp2, doc2) = openController(write("w.txt", Array("foo bar_baz  qux\nação 漢字\n".utf8)))
vp2.applySelection(.caret(0))
var wordStops: [Int] = []
for _ in 0..<3 { vp2.moveWordRight(nil); wordStops.append(doc2.selection.head) }
check(wordStops == [3, 11, 16], "⌥→ por palavra: \(wordStops)")
var backStops: [Int] = []
for _ in 0..<3 { vp2.moveWordLeft(nil); backStops.append(doc2.selection.head) }
check(backStops == [13, 4, 0], "⌥← por palavra: \(backStops)")
vp2.applySelection(.caret(5))
vp2.moveLeftAndModifySelection(nil)
vp2.moveLeftAndModifySelection(nil)
check(doc2.selection == TextSelection(anchor: 5, head: 3), "⇧← cria seleção invertida (âncora 5, cabeça 3)")
vp2.moveRightAndModifySelection(nil)
check(doc2.selection == TextSelection(anchor: 5, head: 4), "⇧→ move só a cabeça")
vp2.moveRight(nil)
check(doc2.selection == .caret(5), "→ com seleção recolhe no fim")
vp2.scrollToBeginningOfDocument(nil)
check(doc2.selection.head == 0, "Home: início da linha")
vp2.scrollToEndOfDocument(nil)
check(doc2.selection.head == 16, "End: fim da linha")
vp2.selectAll(nil)
check(doc2.selection == TextSelection(anchor: 0, head: doc2.byteLength), "⌘A seleciona tudo")

// ───── 4. Enter, Tab; CRLF e LF ─────
vp1.applySelection(.caret(0))
vp1.insertNewline(nil)
check(text(doc1).starts(with: Array("\r\n".utf8)) == false, "Enter num documento com fins mistos usa \\n")
let (_, vp3, doc3) = openController(write("crlf.txt", Array("a\r\nb\r\n".utf8)))
vp3.applySelection(.caret(1))
vp3.insertNewline(nil)
vp3.insertTab(nil)
check(text(doc3) == Array("a\r\n\t\r\nb\r\n".utf8), "Enter num documento CRLF insere \\r\\n; Tab insere \\t")

// ───── 5. Copiar, recortar, colar (área de transferência privada) ─────
let (_, vp4, doc4) = openController(write("cp.txt", Array("ação 漢字 🎉\n".utf8)))
let original4 = text(doc4)
vp4.applySelection(TextSelection(anchor: 0, head: "ação".utf8.count))
vp4.copy(nil)
check(privateBoard.string(forType: .string) == "ação", "copiar: \"ação\"")
vp4.cut(nil)
check(text(doc4) == Array(" 漢字 🎉\n".utf8), "recortar remove a seleção")
vp4.paste(nil)
check(text(doc4) == original4 && doc4.selection == .caret("ação".utf8.count), "colar restaura o texto exato")
check(NSPasteboard.general.changeCount == generalChangeCount, "área de transferência do usuário intocada")

// ───── 6. Setas verticais mantêm a coluna ─────
let (_, vp5, doc5) = openController(write("v.txt", Array("abcdef\nab\nabcdef\n".utf8)))
vp5.applySelection(.caret(5))
vp5.moveDown(nil)
check(doc5.selection.head == 7 + 2, "↓ para linha curta: fim da linha")
vp5.moveDown(nil)
check(doc5.selection.head == 10 + 5, "↓ de novo: volta à coluna original")
vp5.moveUp(nil); vp5.moveUp(nil)
check(doc5.selection.head == 5, "↑↑ volta ao ponto de partida")

// ───── 7. Mouse: clique e arraste ─────
@MainActor
func mouse(_ type: NSEvent.EventType, _ vp: TextViewport, byte: Int, clicks: Int = 1) {
    let r = vp.caretRect(at: byte)
    let p = vp.convert(NSPoint(x: r.minX + 0.5, y: r.midY), to: nil)
    let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: vp.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    if type == .leftMouseDown { vp.mouseDown(with: e) } else { vp.mouseDragged(with: e) }
}
mouse(.leftMouseDown, vp2, byte: 8)
check(doc2.selection == .caret(8), "clique posiciona o cursor")
mouse(.leftMouseDown, vp2, byte: 4)
mouse(.leftMouseDragged, vp2, byte: 11)
check(doc2.selection == TextSelection(anchor: 4, head: 11), "arrastar seleciona")
mouse(.leftMouseDown, vp2, byte: 6, clicks: 2)
check(doc2.selection == TextSelection(anchor: 4, head: 11), "clique duplo seleciona a palavra bar_baz")

// ───── 8. BOM preservado, indicador de modificado ─────
let bomURL = write("bom.txt", [0xEF, 0xBB, 0xBF] + Array("texto\n".utf8))
let (wc6, vp6, doc6) = openController(bomURL)
check(wc6.window?.isDocumentEdited == false, "aberto: não modificado")
vp6.applySelection(.caret(5))
vp6.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
check(wc6.window?.isDocumentEdited == true, "editado: indicador de modificado ligado")
var saved = false
wc6.save { saved = $0 }
check(saved && wc6.window?.isDocumentEdited == false, "salvar desliga o indicador")
check(Array(try! Data(contentsOf: bomURL)) == [0xEF, 0xBB, 0xBF] + Array("texto!\n".utf8), "arquivo salvo com o BOM e a edição")
_ = doc6

// ───── 9. Fechar com alterações não salvas: pergunta; Cancelar mantém; Não salvar fecha sem gravar ─────
vp6.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
let window6 = wc6.window!
check(wc6.windowShouldClose(window6) == false && window6.attachedSheet != nil, "fechar com alterações: não fecha, pergunta")
check(wc6.lastAlert?.buttons.map(\.title) == ["Salvar", "Não salvar", "Cancelar"], "opções: Salvar, Não salvar, Cancelar")
window6.endSheet(window6.attachedSheet!, returnCode: .alertThirdButtonReturn)
pump()
check(window6.isVisible && wc6.hasUnsavedChanges, "Cancelar: janela aberta, alterações mantidas")
_ = wc6.windowShouldClose(window6)
window6.endSheet(window6.attachedSheet!, returnCode: .alertSecondButtonReturn)
pump()
check(!window6.isVisible, "Não salvar: janela fechada")
check(Array(try! Data(contentsOf: bomURL)) == [0xEF, 0xBB, 0xBF] + Array("texto!\n".utf8), "Não salvar: arquivo em disco intacto")

// ───── 10. Alteração externa: oferece Salvar como…, sem sobrescrever ─────
let extURL = write("ext.txt", Array("original\n".utf8))
let (wc7, vp7, _) = openController(extURL)
vp7.applySelection(.caret(0))
vp7.insertText(">", replacementRange: NSRange(location: NSNotFound, length: 0))
try! Data("mudou fora\n".utf8).write(to: extURL)
var result: Bool?
wc7.save { result = $0 }
let w7 = wc7.window!
check(w7.attachedSheet != nil && wc7.lastAlert?.buttons.map(\.title) == ["Salvar como…", "Cancelar"], "alteração externa: oferece Salvar como… e Cancelar")
w7.endSheet(w7.attachedSheet!, returnCode: .alertSecondButtonReturn)
pump()
check(result == false && Array(try! Data(contentsOf: extURL)) == Array("mudou fora\n".utf8), "Cancelar: nada gravado, alteração externa intacta")
let copyURL = dir.appendingPathComponent("ext (cópia).txt")
wc7.saveAs(url: copyURL) { result = $0 }
check(result == true && Array(try! Data(contentsOf: copyURL)) == Array(">original\n".utf8), "Salvar como…: edição gravada no arquivo novo")
check(Array(try! Data(contentsOf: extURL)) == Array("mudou fora\n".utf8) && w7.isDocumentEdited == false, "arquivo alterado fora continua intacto; indicador desligado")
w7.close()

// ───── 11. Linha de 100 mil caracteres ─────
var long = ""
let units = ["abc ", "ação ", "漢字 ", "🎉", "👨\u{200D}👩\u{200D}👧", "e\u{301}", "\u{1100}\u{1161}\u{11A8}"]
var k = 0
while long.count < 100_000 { long += units[k % units.count]; k += 1 }
let longBytes = Array(("antes\n" + long + "\ndepois\n").utf8)
let (wc8, vp8, doc8) = openController(write("longa.txt", longBytes))
vp8.applySelection(.caret(6))
vp8.moveToEndOfLine(nil)
check(doc8.selection.head == 6 + long.utf8.count, "linha longa: ⌘→ vai ao fim da linha")
let endX = vp8.caretRect(at: doc8.selection.head).minX
vp8.display()
check(endX > 0 && endX < vp8.bounds.width, "linha longa: cursor visível no fim (x = \(Int(endX)))")
vp8.moveLeft(nil)
check(doc8.selection.head == 6 + characterBoundaries(long).dropLast().last!, "linha longa: ← recua um Character a partir do fim")
vp8.moveRight(nil)
vp8.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0))
vp8.deleteBackward(nil)
check(text(doc8) == longBytes, "linha longa: digitar e apagar no fim restaura os bytes")
wc8.window?.close()

// ───── 12. Digitação num arquivo de 100 MiB (informativo; meta do R3 é do E5) ─────
let line = "    let ação = \"漢字 🎉\"; // comentário com texto\r\n"
var big = [UInt8]()
big.reserveCapacity(100 << 20)
let lb = Array(line.utf8)
while big.count + lb.count <= 100 << 20 { big += lb }
let (wc9, vp9, doc9) = openController(write("grande.txt", big))
let middle = (big.count / 2) / lb.count * lb.count
vp9.applySelection(.caret(middle))
var keys: [Double] = []
for c in "digitando no meio".map(String.init) {
    let t = CACurrentMediaTime()
    vp9.insertText(c, replacementRange: NSRange(location: NSNotFound, length: 0))
    vp9.displayIfNeeded()
    CATransaction.flush()
    keys.append(CACurrentMediaTime() - t)
    pump(1.0 / 60)
}
keys.sort()
print(String(format: "     100 MiB: tecla → desenho p50 %.2f ms, p95 %.2f ms, máx %.2f ms (n=%d)", keys[keys.count / 2] * 1000, keys[keys.count * 95 / 100] * 1000, keys.last! * 1000, keys.count))
check(doc9.contents.count == big.count + "digitando no meio".utf8.count, "100 MiB: texto inserido, tamanho confere")
wc9.window?.close()
_ = wc1

// ═════ E4: desfazer e refazer ═════
nonisolated(unsafe) var fakeNow: CFTimeInterval = 1000
@MainActor
func typeChars(_ vp: TextViewport, _ text: String, step: CFTimeInterval = 0.1) {
    for c in text {
        fakeNow += step
        vp.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0))
    }
}

let (wcU, vpU, docU) = openController(write("undo.txt", Array("base\n".utf8)))
vpU.clock = { fakeNow }
let baseU = text(docU)
vpU.applySelection(.caret(4))
typeChars(vpU, " hello world")
check(String(decoding: docU.contents, as: UTF8.self) == "base hello world\n", "E4 digitação")
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello \n", "E4 ⌘Z desfaz a última palavra (\"world\")")
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base \n", "E4 ⌘Z de novo desfaz \"hello \" (palavra nova depois de espaço abre grupo)")
vpU.undo(nil)
check(text(docU) == baseU && docU.selection == .caret(4), "E4 ⌘Z de novo desfaz o espaço inicial e restaura o cursor")
vpU.redo(nil); vpU.redo(nil); vpU.redo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello world\n" && docU.selection == .caret(16), "E4 ⇧⌘Z três vezes refaz tudo, cursor no fim")

// Pausa separa grupos.
typeChars(vpU, "abc")
fakeNow += 2
typeChars(vpU, "def")
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldabc\n", "E4 pausa de 2 s separa grupos")
// Mover o cursor separa grupos.
typeChars(vpU, "xy")
vpU.moveLeft(nil)
typeChars(vpU, "Z")
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldabcxy\n", "E4 mover o cursor separa grupos")
// Exclusão agrupada; pausa separa.
vpU.moveToEndOfLine(nil)
for _ in 0..<3 { fakeNow += 0.1; vpU.deleteBackward(nil) }
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldab\n", "E4 três ⌫ seguidos")
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldabcxy\n" && docU.selection == .caret(21), "E4 ⌘Z restaura os três caracteres apagados de uma vez")
// Colar, recortar, apagar seleção e Enter são unidades próprias.
typeChars(vpU, "q")
privateBoard.clearContents(); privateBoard.setString("COLADO", forType: .string)
vpU.paste(nil)
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldabcxyq\n", "E4 colar é uma unidade: ⌘Z tira só o colado")
vpU.applySelection(TextSelection(anchor: 10, head: 5)) // "hello", invertida
vpU.cut(nil)
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldabcxyq\n" && docU.selection == TextSelection(anchor: 10, head: 5), "E4 recortar é uma unidade; ⌘Z restaura a seleção invertida")
typeChars(vpU, "OLÁ")
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldabcxyq\n" && docU.selection == TextSelection(anchor: 10, head: 5), "E4 digitar sobre a seleção e ⌘Z: texto e seleção invertida restaurados")
vpU.applySelection(.caret(4))
vpU.insertNewline(nil)
typeChars(vpU, "n")
vpU.undo(nil); vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self) == "base hello worldabcxyq\n", "E4 Enter é uma unidade própria")

// Indicador de modificado acompanha o histórico.
var savedU = false
wcU.save { savedU = $0 }
check(savedU && wcU.window?.isDocumentEdited == false, "E4 salvo: não modificado")
typeChars(vpU, "!")
check(wcU.window?.isDocumentEdited == true, "E4 depois de digitar: modificado")
vpU.undo(nil)
check(wcU.window?.isDocumentEdited == false, "E4 ⌘Z até o salvo: não modificado")
vpU.undo(nil)
check(wcU.window?.isDocumentEdited == true, "E4 ⌘Z além do salvo: modificado")
vpU.redo(nil)
check(wcU.window?.isDocumentEdited == false, "E4 ⇧⌘Z de volta ao salvo: não modificado")
// Salvar no meio da digitação encerra o grupo.
vpU.applySelection(.caret(0))
typeChars(vpU, "ab")
wcU.save { savedU = $0 }
typeChars(vpU, "cd")
vpU.undo(nil)
check(String(decoding: docU.contents, as: UTF8.self).hasPrefix("abbase") && wcU.window?.isDocumentEdited == false, "E4 salvar no meio da palavra: ⌘Z volta exatamente ao salvo")
let undoItem = NSMenuItem(title: "Desfazer", action: #selector(TextViewport.undo(_:)), keyEquivalent: "z")
check(vpU.validateMenuItem(undoItem) == docU.canUndo, "E4 menu Desfazer habilitado conforme o histórico")
wcU.window?.close()

// Unicode, ZWJ, combinantes e CRLF.
let uniStart = Array("início\r\nfim\r\n".utf8)
let (wcV, vpV, docV) = openController(write("uni.txt", uniStart))
vpV.clock = { fakeNow }
vpV.applySelection(.caret(9)) // depois de "início\r\n" (o "í" tem 2 bytes)
for piece in ["👨\u{200D}👩\u{200D}👧", "e\u{301}", "\u{1100}\u{1161}\u{11A8}", "漢字"] {
    fakeNow += 0.1
    vpV.insertText(piece, replacementRange: NSRange(location: NSNotFound, length: 0))
}
vpV.insertNewline(nil)
fakeNow += 0.1; vpV.deleteBackward(nil)
fakeNow += 0.1; vpV.deleteBackward(nil)
while docV.canUndo { vpV.undo(nil) }
check(text(docV) == uniStart && docV.selection == .caret(9), "E4 Unicode e CRLF: ⌘Z até o fim restaura os bytes exatos")
while docV.canRedo { vpV.redo(nil) }
let redoneOK = String(decoding: docV.contents, as: UTF8.self).hasPrefix("início\r\n👨\u{200D}👩\u{200D}👧e\u{301}\u{1100}\u{1161}\u{11A8}漢")
check(redoneOK, "E4 Unicode: ⇧⌘Z até o fim refaz a sequência, com a família e o hangul inteiros")
wcV.window?.close()

// Linha longa.
let (wcW, vpW, docW) = openController(write("longa2.txt", longBytes))
vpW.clock = { fakeNow }
vpW.applySelection(.caret(6 + long.utf8.count))
typeChars(vpW, "fim")
vpW.applySelection(.caret(6 + 1000))
typeChars(vpW, "meio")
vpW.undo(nil); vpW.undo(nil)
check(text(docW) == longBytes, "E4 linha de 100 mil caracteres: ⌘Z restaura os bytes")
wcW.window?.close()

// Colagem grande (30 MiB): ⌘Z e ⇧⌘Z.
let (wcX, vpX, docX) = openController(write("x.txt", Array("x\n".utf8)))
let bigPaste = String(repeating: "colado 漢字 🎉 ação\r\n", count: (30 << 20) / 26)
privateBoard.clearContents(); privateBoard.setString(bigPaste, forType: .string)
vpX.applySelection(.caret(1))
var t0 = CACurrentMediaTime()
_ = privateBoard.string(forType: .string)
let tRead = CACurrentMediaTime() - t0
t0 = CACurrentMediaTime()
vpX.paste(nil)
let tPaste = CACurrentMediaTime() - t0
t0 = CACurrentMediaTime(); vpX.undo(nil); let tUndo = CACurrentMediaTime() - t0
let undoneOK = text(docX) == Array("x\n".utf8)
t0 = CACurrentMediaTime(); vpX.redo(nil); let tRedo = CACurrentMediaTime() - t0
print(String(format: "     colar %d MiB: %.1f ms (referência: ler a área de transferência como String levou %.1f ms à parte); desfazer %.1f ms; refazer %.1f ms", bigPaste.utf8.count >> 20, tPaste * 1000, tRead * 1000, tUndo * 1000, tRedo * 1000))
check(undoneOK && docX.contents.count == 2 + bigPaste.utf8.count, "E4 colagem de 30 MiB: ⌘Z e ⇧⌘Z exatos")
wcX.window?.close()

// ═════ E5: renderização incremental ═════

/// O que está na tela agora (o conteúdo da camada), sem pedir um novo desenho.
@MainActor
func screenPixels(_ v: NSView) -> [UInt8]? {
    guard let layer = v.layer else { return nil }
    let scale = v.window?.backingScaleFactor ?? 2
    let w = Int(v.bounds.width * scale), h = Int(v.bounds.height * scale)
    guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.scaleBy(x: scale, y: scale)
    // Numa view "flipped", a inversão vem de uma camada acima desta (o conteúdo aparece
    // invertido na tela): a captura isolada acompanha, na orientação da referência.
    if layer.contentsAreFlipped() {
        ctx.translateBy(x: 0, y: v.bounds.height)
        ctx.scaleBy(x: 1, y: -1)
    }
    layer.render(in: ctx)
    return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
}

@MainActor
func draw(_ vp: TextViewport) { vp.displayIfNeeded(); CATransaction.flush() }

/// A tela de `vp` é igual à de uma janela nova com o mesmo texto e cursor?
@MainActor
func sameAsFresh(_ vp: TextViewport, _ doc: EditorDocument) -> Bool {
    vp.caretOn = true; vp.needsDisplay = true; draw(vp)
    let shown = screenPixels(vp)
    let (wc, ref, _) = openController(write("fresco-\(CACurrentMediaTime()).txt", text(doc)))
    ref.applySelection(doc.selection); ref.needsDisplay = true; draw(ref)
    let same = shown != nil && ref.frame == vp.frame && screenPixels(ref) == shown
    wc.window?.close()
    return same
}

// Redesenho parcial: depois de várias edições desenhadas só nas linhas sujas, a tela
// é igual à de uma janela nova aberta com o mesmo texto (sem caches compartilhados).
let partialText = "linha um\nlinha dois\nlinha três 漢字 🎉\nquatro\ncinco\n"
let (wcP, vpP, docP) = openController(write("parcial.txt", Array(partialText.utf8)))
vpP.needsDisplay = true; draw(vpP)
vpP.applySelection(.caret(8)); draw(vpP)
var drawnPerKey: [Int] = []
for ch in "abc" {
    vpP.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
    draw(vpP)
    drawnPerKey.append(vpP.lastFrame.drawnLines)
}
check(drawnPerKey.allSatisfy { $0 >= 1 && $0 <= 2 }, "E5 digitar redesenha só a linha editada: \(drawnPerKey) linhas por tecla")
// Mesmo número de linhas, várias linhas trocadas: "umabc\nlinha" → "UM\nLINHA".
let umStart = 6, umEnd = umStart + "umabc\nlinha".utf8.count
vpP.applySelection(TextSelection(anchor: umStart, head: umEnd)); draw(vpP)
vpP.insert("UM\nLINHA"); draw(vpP)
check(text(docP) == Array("linha UM\nLINHA dois\nlinha três 漢字 🎉\nquatro\ncinco\n".utf8), "E5 colar duas linhas sobre duas linhas")
check(sameAsFresh(vpP, docP), "E5 colar duas linhas sobre duas linhas: a tela mostra as duas linhas novas")
vpP.deleteBackward(nil); draw(vpP)
vpP.undo(nil); draw(vpP)
vpP.redo(nil); draw(vpP)
vpP.applySelection(TextSelection(anchor: docP.lineStartByte(2), head: docP.lineStartByte(2) + 5)); draw(vpP)
vpP.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0)); draw(vpP)
vpP.blinkTimer?.invalidate()
let shownP = screenPixels(vpP)
let finalP = text(docP), headP = docP.selection.head
let (wcR, vpR, docR) = openController(write("referencia.txt", finalP))
vpR.applySelection(.caret(headP)); vpR.needsDisplay = true; draw(vpR)
vpR.blinkTimer?.invalidate()
let shownR = screenPixels(vpR)
check(docR.selection == docP.selection && vpR.frame == vpP.frame, "E5 referência na mesma posição e seleção")
check(shownP != nil && shownP == shownR, "E5 tela depois de redesenhos parciais é idêntica à de uma janela nova (\(shownP?.count ?? 0) bytes de pixels)")
wcR.window?.close()
// Controle: uma letra diferente muda a imagem (a comparação enxerga o texto).
var otherP = finalP; otherP[0] = UInt8(ascii: "L")
let (wcO, vpO, _) = openController(write("controle.txt", otherP))
vpO.applySelection(.caret(headP)); vpO.needsDisplay = true; draw(vpO); vpO.blinkTimer?.invalidate()
check(screenPixels(vpO) != shownR, "E5 controle: texto diferente dá imagem diferente")
wcO.window?.close()
// Linha alterada por várias edições sem mudar a contagem não fica com composição velha.
check(vpP.lineCache.keys.allSatisfy { $0 < docP.lineCount }, "E5 cache de linhas só com linhas existentes")
wcP.window?.close()

// Linha longa: os segmentos mantidos depois de editar são os mesmos de uma medição nova.
var longE5 = ""
var unitsE5 = 0
let piecesE5 = ["abc ", "ação ", "漢字 ", "🎉", "e\u{301}"]
var kE5 = 0
while unitsE5 < 60_000 { let u = piecesE5[kE5 % piecesE5.count]; longE5 += u; unitsE5 += u.count; kE5 += 1 }
let (wcL, vpL, docL) = openController(write("longa-e5.txt", Array(("antes\n" + longE5 + "\ndepois\n").utf8)))
@MainActor
func segmentsAgree(_ what: String) {
    draw(vpL)
    let caretBefore = vpL.caretRect(at: docL.selection.head)
    guard let kept = vpL.segmented[1]?.entries else { check(false, what + ": sem segmentos"); return }
    vpL.segmented.removeAll(); vpL.segmentCache.removeAll()
    let caretAfter = vpL.caretRect(at: docL.selection.head)
    let fresh = vpL.segmented[1]?.entries ?? []
    let n = min(kept.count, fresh.count)
    let same = n > 0 && (0..<n).allSatisfy { i in
        kept[i].start == fresh[i].start && kept[i].bytes == fresh[i].bytes && kept[i].window == fresh[i].window
            && abs(kept[i].x - fresh[i].x) < 0.001 && abs(kept[i].width - fresh[i].width) < 0.001
    }
    check(same && abs(caretBefore.minX - caretAfter.minX) < 0.001, what + " (\(n) segmentos comparados)")
}
var midL = 6 + longE5.utf8.count / 2
let bytesL = Array(longE5.utf8)
while (bytesL[midL - 6] & 0xC0) == 0x80 { midL += 1 }
// Volta ao início de um Character (o "e" de "e\u{301}" não pode perder o acento).
midL = 6 + characterBoundaries(longE5).last(where: { $0 <= midL - 6 })!
vpL.applySelection(.caret(midL)); draw(vpL)
for ch in "digitado no meio " { vpL.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0)); draw(vpL) }
segmentsAgree("E5 linha longa: segmentos mantidos ao digitar no meio são os de uma medição nova")
for _ in 0..<5 { vpL.deleteBackward(nil); draw(vpL) }
segmentsAgree("E5 linha longa: segmentos mantidos ao apagar")
vpL.insertText("\u{301}", replacementRange: NSRange(location: NSNotFound, length: 0)); draw(vpL)
segmentsAgree("E5 linha longa: acento combinante junta-se ao caractere anterior")
vpL.applySelection(.caret(6 + longE5.utf8.count + 17 - 5)); draw(vpL)
vpL.insertText("fim", replacementRange: NSRange(location: NSNotFound, length: 0)); draw(vpL)
segmentsAgree("E5 linha longa: digitar perto do fim")
vpL.applySelection(.caret(midL)); draw(vpL)
vpL.insertNewline(nil); draw(vpL)
vpL.undo(nil); draw(vpL)
segmentsAgree("E5 linha longa: Enter no meio e ⌘Z")
wcL.window?.close()

// ───── R3: camadas por linha = desenho de referência (um só contexto, sem caches) ─────

/// Desenha o viewport inteiro como a view desenhava antes das camadas (bloco 2 / E5):
/// fundo, seleção, texto, cursor e margem num único contexto, compondo tudo de novo a
/// partir do texto do núcleo (nenhum cache nem camada do viewport é usado).
/// Camada de teste que desenha com um bloco (a referência passa pelo mesmo caminho do
/// Core Animation que as camadas do viewport: mesmo espaço de cores e mesma rasterização).
final class PaintLayer: CALayer {
    nonisolated(unsafe) var paint: ((CGContext) -> Void)?
    override func draw(in ctx: CGContext) {
        if !contentsAreFlipped() { ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1) }
        paint?(ctx)
    }
    override func action(forKey event: String) -> CAAction? { nil }
}

@MainActor
func referencePixels(_ vp: TextViewport) -> [UInt8]? {
    guard let doc = vp.document, let root = vp.layer else { return nil }
    let scale = vp.window?.backingScaleFactor ?? 2
    let w = Int(vp.bounds.width * scale), h = Int(vp.bounds.height * scale)
    var bg: CGColor!, fg: CGColor!, selC: CGColor!, num: CGColor!, sep: CGColor!
    vp.effectiveAppearance.performAsCurrentDrawingAppearance {
        bg = NSColor.textBackgroundColor.cgColor; fg = NSColor.textColor.cgColor; selC = NSColor.selectedTextBackgroundColor.cgColor
        num = NSColor.secondaryLabelColor.cgColor; sep = NSColor.separatorColor.cgColor
        referenceMatchColor = TextViewport.matchColor.cgColor
    }
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.scaleBy(x: scale, y: scale)
    if root.contentsAreFlipped() { ctx.translateBy(x: 0, y: vp.bounds.height); ctx.scaleBy(x: 1, y: -1) }
    // Três passos, cada um no seu contexto: fundo e seleção; texto; cursor e margem.
    for phase in 0..<3 {
        let paintLayer = PaintLayer()
        paintLayer.frame = vp.bounds
        paintLayer.contentsScale = scale
        paintLayer.isOpaque = phase == 0
        paintLayer.paint = { ctx in MainActor.assumeIsolated { paintReference(vp, doc, ctx, phase: phase, bg: bg, fg: fg, selC: selC, num: num, sep: sep) } }
        root.addSublayer(paintLayer)
        paintLayer.setNeedsDisplay()
        paintLayer.displayIfNeeded()
        paintLayer.render(in: ctx)
        paintLayer.removeFromSuperlayer()
    }
    return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
}

nonisolated(unsafe) var referenceMatchColor: CGColor?

@MainActor
func paintReference(_ vp: TextViewport, _ doc: EditorDocument, _ ctx: CGContext, phase: Int, bg: CGColor, fg: CGColor, selC: CGColor, num: CGColor, sep: CGColor) {
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    if phase == 0 {
        ctx.setFillColor(bg)
        ctx.fill(vp.bounds)
    } else {
        ctx.clear(vp.bounds)
    }
    let scrollX = vp.frame.minX, scrollY = vp.frame.minY, lh = vp.lineHeight
    let first = max(0, Int(floor(scrollY / lh)))
    let lines = doc.visibleLines(first: first, count: Int(ceil(vp.bounds.height / lh)) + 1)
    let originX = vp.gutterWidth + vp.textInset - scrollX
    let viewRight = scrollX + vp.bounds.width - vp.gutterWidth
    // Peças de cada linha: a linha inteira, ou os segmentos (medidos do início) até a borda direita.
    func pieces(_ vl: VisibleLine) -> [(CTLine, CGFloat, Int, String)] {
        if vl.isComplete && vl.utf16Length <= TextViewport.segmentThreshold { return [(vp.compose(vl.text), 0, 0, vl.text)] }
        var out: [(CTLine, CGFloat, Int, String)] = []
        var x: CGFloat = 0, start = 0
        while let seg = doc.segment(line: vl.index, start: start) {
            let ct = vp.compose(seg.text)
            out.append((ct, x, seg.start, seg.text))
            x += TextViewport.width(ct)
            guard let n = seg.next, x <= viewRight + 4096 else { break }
            start = n
        }
        return out
    }
    func xAt(_ ps: [(CTLine, CGFloat, Int, String)], _ o: Int) -> CGFloat {
        guard let p = ps.last(where: { $0.2 <= o }) else { return 0 }
        return p.1 + CTLineGetOffsetForStringIndex(p.0, TextViewport.utf16Offset(in: p.3, byteOffset: o - p.2), nil)
    }
    let sel = doc.selection
    var all: [Int: [(CTLine, CGFloat, Int, String)]] = [:]
    for vl in lines { all[vl.index] = pieces(vl) }
    // D3: ocorrências da busca, atrás da seleção (só na revisão da busca).
    if phase == 0, let h = vp.searchHighlights, h.revision == doc.revision, let mc = referenceMatchColor {
        ctx.setFillColor(mc)
        for i in 0..<h.count {
            let r = h.range(i)
            for vl in lines where r.upperBound > vl.startByte && r.lowerBound <= vl.startByte + vl.byteLength {
                let ps = all[vl.index]!
                let a = max(r.lowerBound, vl.startByte) - vl.startByte
                let b = min(r.upperBound, vl.startByte + vl.byteLength) - vl.startByte
                let x1 = xAt(ps, a)
                let x2 = r.upperBound > vl.startByte + vl.byteLength ? xAt(ps, vl.byteLength) + vp.advance / 2 : xAt(ps, b)
                if x2 > x1 { ctx.fill(CGRect(x: originX + x1, y: CGFloat(vl.index) * lh - scrollY, width: x2 - x1, height: lh)) }
            }
        }
    }
    if phase == 0 && !sel.isEmpty {
        ctx.setFillColor(selC)
        for vl in lines where sel.range.upperBound >= vl.startByte && sel.range.lowerBound <= vl.startByte + vl.byteLength {
            let ps = all[vl.index]!
            let a = max(sel.range.lowerBound, vl.startByte) - vl.startByte
            let b = min(sel.range.upperBound, vl.startByte + vl.byteLength) - vl.startByte
            let x1 = xAt(ps, a)
            let x2 = sel.range.upperBound > vl.startByte + vl.byteLength ? xAt(ps, vl.byteLength) + vp.advance / 2 : xAt(ps, b)
            ctx.fill(CGRect(x: originX + x1, y: CGFloat(vl.index) * lh - scrollY, width: max(0, x2 - x1), height: lh))
        }
    }
    if phase == 1 { for vl in lines {
        for p in all[vl.index]! {
            ctx.setFillColor(fg)
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: originX + p.1, y: CGFloat(vl.index) * lh - scrollY + vp.ascent)
            CTLineDraw(p.0, ctx)
        }
    } }
    guard phase == 2 else { return }
    ctx.setFillColor(fg)
    if sel.isEmpty, vp.caretOn, vp.window?.firstResponder === vp, let vl = lines.first(where: { sel.head >= $0.startByte && sel.head <= $0.startByte + $0.byteLength }) {
        ctx.fill(CGRect(x: floor(originX + xAt(all[vl.index]!, sel.head - vl.startByte)), y: CGFloat(vl.index) * lh - scrollY, width: 1.5, height: lh))
    }
    ctx.setFillColor(bg)
    ctx.fill(CGRect(x: 0, y: 0, width: vp.gutterWidth, height: vp.bounds.height))
    ctx.setFillColor(sep)
    ctx.fill(CGRect(x: vp.gutterWidth - 1, y: 0, width: 1, height: vp.bounds.height))
    ctx.setFillColor(num)
    for vl in lines {
        let n = vp.compose(String(vl.index + 1))
        ctx.textPosition = CGPoint(x: vp.gutterWidth - vp.textInset - 4 - TextViewport.width(n), y: CGFloat(vl.index) * lh - scrollY + vp.ascent)
        CTLineDraw(n, ctx)
    }
}

/// Compara a tela (camadas) com a referência: pixels diferentes e maior diferença de canal.
@MainActor
func matchesReference(_ vp: TextViewport, _ what: String) {
    vp.blinkTimer?.invalidate()
    vp.caretOn = true
    vp.needsDisplay = true
    draw(vp)
    guard let shown = screenPixels(vp), let ref = referencePixels(vp), shown.count == ref.count else { check(false, what + ": sem imagem"); return }
    var differing = 0, worst = 0
    for i in stride(from: 0, to: shown.count, by: 4) {
        var d = 0
        for c in 0..<4 { d = max(d, abs(Int(shown[i + c]) - Int(ref[i + c]))) }
        if d > 0 { differing += 1; worst = max(worst, d) }
    }
    if differing > 0, ProcessInfo.processInfo.environment["ORKA_DUMP"] != nil {
        let scale = Int(vp.window?.backingScaleFactor ?? 2)
        let w = Int(vp.bounds.width) * scale
        var boxes: [String: (Int, Int, Int, Int, Int)] = [:] // faixa de diferença → minX, maxX, minY, maxY, n
        for i in stride(from: 0, to: shown.count, by: 4) {
            var d = 0
            for c in 0..<4 { d = max(d, abs(Int(shown[i + c]) - Int(ref[i + c]))) }
            guard d > 0 else { continue }
            let px = (i / 4) % w, py = (i / 4) / w
            let k = d > 2 ? "forte" : "fraca"
            let b = boxes[k] ?? (Int.max, 0, Int.max, 0, 0)
            boxes[k] = (min(b.0, px), max(b.1, px), min(b.2, py), max(b.3, py), b.4 + 1)
        }
        for (k, b) in boxes { print("     \(what) diferença \(k): \(b.4) px, x \(b.0 / scale)...\(b.1 / scale) pt, y \(b.2 / scale)...\(b.3 / scale) pt; margem \(vp.gutterWidth)") }
    }
    if differing > 0, let dirOut = ProcessInfo.processInfo.environment["ORKA_DUMP"] {
        let scale = vp.window?.backingScaleFactor ?? 2
        let w = Int(vp.bounds.width * scale), h = shown.count / 4 / w
        var diff = ref
        for i in stride(from: 0, to: diff.count, by: 4) {
            var d = 0
            for c in 0..<4 { d = max(d, abs(Int(shown[i + c]) - Int(ref[i + c]))) }
            if d > 2 { diff[i] = 255; diff[i + 1] = 0; diff[i + 2] = 0; diff[i + 3] = 255 } else if d > 0 { diff[i] = 0; diff[i + 1] = 0; diff[i + 2] = 255; diff[i + 3] = 255 }
        }
        for (name, px) in [("tela", shown), ("ref", ref), ("dif", diff)] {
            var copy = px
            let img = copy.withUnsafeMutableBytes { buf in
                CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
            }
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dirOut)/\(what.replacingOccurrences(of: " ", with: "_"))-\(name).png"))
        }
    }
    // Tolerância de 1 nível: arredondamento da composição na borda fracionária da margem.
    check(worst <= 1, what + ": tela = referência (\(differing) pixels diferentes de \(shown.count / 4), maior diferença \(worst) de 255)")
}

// Sem emoji colorido: com ele, o Core Animation rasteriza a camada de outro jeito, e no
// contexto único da referência isso alteraria as demais linhas (as linhas com emoji são
// cobertas pela comparação com uma janela nova, acima).
let refText = "func exemplo() {\n\tlet ação = \"漢字 e\u{301}\" // comentário\r\n    return x + \u{1100}\u{1161}\u{11A8} \u{0915}\u{094D}\u{0937}\n}\n\n" + (1...80).map { "linha \($0) " + String(repeating: "abc ", count: $0 % 30) }.joined(separator: "\n") + "\n"
let (wcF, vpF, docF) = openController(write("referencia-camadas.txt", Array(refText.utf8)))
vpF.applySelection(.caret(5))
matchesReference(vpF, "R3 abertura")
for ch in "xyz" { vpF.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0)); draw(vpF) }
matchesReference(vpF, "R3 depois de digitar")
vpF.applySelection(TextSelection(anchor: 8, head: docF.lineStartByte(3) + 4)); draw(vpF)
matchesReference(vpF, "R3 seleção em várias linhas")
vpF.applySelection(.caret(docF.lineStartByte(2))); draw(vpF)
vpF.insertNewline(nil); draw(vpF)
vpF.insertNewline(nil); draw(vpF)
matchesReference(vpF, "R3 Enter: linhas de baixo deslocadas sem redesenhar")
vpF.deleteBackward(nil); draw(vpF)
vpF.undo(nil); draw(vpF)
matchesReference(vpF, "R3 apagar quebra e desfazer")
vpF.scrollView?.contentView.scroll(to: NSPoint(x: 0, y: 30 * vpF.lineHeight)); vpF.scrollView?.reflectScrolledClipView(vpF.scrollView!.contentView); draw(vpF)
matchesReference(vpF, "R3 rolagem vertical")
vpF.applySelection(.caret(docF.lineStartByte(70) + 100)); draw(vpF)
matchesReference(vpF, "R3 rolagem horizontal até o cursor")
// D3: destaque das ocorrências da busca (camada própria) = referência.
vpF.scrollView?.contentView.scroll(to: .zero); vpF.scrollView?.reflectScrolledClipView(vpF.scrollView!.contentView)
@MainActor func highlight(_ needle: String) {
    let snap = docF.searchSnapshot()
    vpF.searchHighlights = snap.findAll(SearchOptions(text: needle), limit: 10_000)
    draw(vpF)
}
highlight("abc")
vpF.applySelection(.caret(0)); draw(vpF)
matchesReference(vpF, "D3 destaque das ocorrências")
highlight("ção")
matchesReference(vpF, "D3 destaque com acentos e CRLF")
vpF.applySelection(TextSelection(anchor: docF.lineStartByte(6), head: docF.lineStartByte(6) + 20)); draw(vpF)
highlight("abc")
matchesReference(vpF, "D3 destaque sob a seleção")
highlight("abc \nlinha")
check((vpF.searchHighlights?.count ?? 0) > 10, "D3 há ocorrências que atravessam a quebra de linha")
matchesReference(vpF, "D3 ocorrência que atravessa a quebra de linha")
// Na aparência escura, com o cursor (a borda fracionária de uma seleção translúcida
// difere em até 3 níveis da referência: anterior à D3, ver o registro).
vpF.applySelection(.caret(0))
highlight("abc")
wcF.window?.appearance = NSAppearance(named: .darkAqua); draw(vpF)
matchesReference(vpF, "D3 destaque na aparência escura")
vpF.searchHighlights = nil
draw(vpF)
matchesReference(vpF, "R3 aparência escura")
wcF.window?.appearance = nil
wcF.window?.close()

var longRef = ""
var unitsRef = 0
var kRef = 0
let piecesRef = ["abc ", "ação ", "漢字 ", "e\u{301}", "\u{1100}\u{1161}\u{11A8} "]
while unitsRef < 60_000 { let u = piecesRef[kRef % piecesRef.count]; longRef += u; unitsRef += u.count; kRef += 1 }
let (wcG, vpG, docG) = openController(write("referencia-longa.txt", Array(("antes\n" + longRef + "\ndepois\n").utf8)))
vpG.applySelection(.caret(6)); draw(vpG)
matchesReference(vpG, "R3 linha longa no início")
var midG = 6 + characterBoundaries(longRef)[longRef.count / 2]
vpG.applySelection(.caret(midG)); draw(vpG)
for _ in 0..<50 { vpG.needsDisplay = true; draw(vpG); if !vpG.lastFrame.deferred { break } }
for ch in "meio" { vpG.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0)); draw(vpG) }
midG += 4
matchesReference(vpG, "R3 linha longa no meio, depois de digitar")
vpG.applySelection(TextSelection(anchor: midG - 40, head: midG + 40)); draw(vpG)
matchesReference(vpG, "R3 seleção na linha longa")
wcG.window?.close()

// Posição do cursor pelos runs = Core Text, em todos os limites de Character.
let caretProbe = TextViewport()
for sample in [line1, "abc ação 漢字 🎉 e\u{301} 한국어 \t tab", "inglês עברית العربية misto 123", String(repeating: "ação 漢字 🎉 ", count: 400)] {
    let ct = caretProbe.compose(sample)
    let bounds16 = characterBoundaries(sample).map { TextViewport.utf16Offset(in: sample, byteOffset: $0) }
    let worst = bounds16.map { abs(TextViewport.caretX(ct, $0) - CTLineGetOffsetForStringIndex(ct, $0, nil)) }.max() ?? 0
    check(worst < 0.01, "E5 cursor pelos runs igual ao Core Text (\(sample.count) caracteres, diferença máx \(String(format: "%.4f", worst)))")
}

/// Segmentos medidos de `vp` na linha 1 iguais aos de uma medição nova.
@MainActor
func segmentsAgreeIn(_ vp: TextViewport, _ doc: EditorDocument, _ what: String) {
    draw(vp)
    let caretBefore = vp.caretRect(at: doc.selection.head)
    guard let kept = vp.segmented[1]?.entries else { check(false, what + ": sem segmentos"); return }
    vp.segmented.removeAll(); vp.segmentCache.removeAll()
    let caretAfter = vp.caretRect(at: doc.selection.head)
    let fresh = vp.segmented[1]?.entries ?? []
    let n = min(kept.count, fresh.count)
    let same = n > 0 && (0..<n).allSatisfy { i in
        kept[i].start == fresh[i].start && kept[i].bytes == fresh[i].bytes && kept[i].window == fresh[i].window
            && abs(kept[i].x - fresh[i].x) < 0.001 && abs(kept[i].width - fresh[i].width) < 0.001
    }
    check(same && abs(caretBefore.minX - caretAfter.minX) < 0.001, what + " (\(n) segmentos comparados)")
}
let oneMiBForIME: URL = {
    let line = Array("    let ação = \"漢字 🎉\"; // comentário com texto\r\n".utf8)
    var b = [UInt8](); while b.count + line.count <= 1 << 20 { b += line }
    return write("ime-1mib.txt", b)
}()

// ═════ E6: método de entrada (texto marcado, R5) ═════

let noRange = NSRange(location: NSNotFound, length: 0)

/// Texto marcado com segmentos: (texto, ativo?) por segmento, como o japonês envia.
func clauses(_ parts: [(String, Bool)]) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for (i, (t, active)) in parts.enumerated() {
        out.append(NSAttributedString(string: t, attributes: [
            .markedClauseSegment: i,
            .underlineStyle: active ? NSUnderlineStyle.thick.rawValue : NSUnderlineStyle.single.rawValue,
        ]))
    }
    return out
}

/// Retângulo da tela → coordenadas da view.
@MainActor
func viewRect(_ vp: TextViewport, _ screen: NSRect) -> NSRect { vp.convert(vp.window!.convertFromScreen(screen), from: nil) }

// 1. Japonês: "nihon" → にほん → 日本語 (dois segmentos, o primeiro ativo) → Enter.
let imeText = "início: \nsegunda linha\n"
let (wcJ, vpJ, docJ) = openController(write("ime.txt", Array(imeText.utf8)))
let anchorJ = "início: ".utf8.count
vpJ.applySelection(.caret(anchorJ)); draw(vpJ)
let beforeJ = text(docJ)
let undoableBeforeJ = docJ.canUndo
let anchorJ16 = docJ.utf16(ofByte: anchorJ)
for (s, n) in [("n", 1), ("に", 1), ("にh", 2), ("にほ", 2), ("にほn", 3), ("にほん", 3)] {
    vpJ.setMarkedText(s, selectedRange: NSRange(location: n, length: 0), replacementRange: noRange)
    draw(vpJ)
}
check(text(docJ) == beforeJ && vpJ.hasMarkedText() && !docJ.isModified, "E6 composição: o documento não muda enquanto o texto está marcado")
check(vpJ.markedRange() == NSRange(location: anchorJ16, length: 3) && vpJ.selectedRange() == NSRange(location: anchorJ16 + 3, length: 0), "E6 markedRange e selectedRange no texto marcado")
vpJ.setMarkedText(clauses([("日本", true), ("語", false)]), selectedRange: NSRange(location: 0, length: 2), replacementRange: noRange)
draw(vpJ)
let cl = vpJ.composition?.clauses ?? []
check(cl.count == 2 && cl[0].thick && !cl[1].thick && cl[0].range == NSRange(location: 0, length: 2) && cl[1].range == NSRange(location: 2, length: 1),
      "E6 segmentos e sublinhados de setMarkedText: 2 segmentos, o ativo grosso")
check(vpJ.attributedSubstring(forProposedRange: vpJ.markedRange(), actualRange: nil)?.string == "日本語", "E6 attributedSubstring do texto marcado")
check(vpJ.attributedSubstring(forProposedRange: NSRange(location: anchorJ16 - 2, length: 2 + 3 + 3), actualRange: nil)?.string == ": 日本語\nse",
      "E6 attributedSubstring atravessa documento, texto marcado e documento")
check(vpJ.selectedRange() == NSRange(location: anchorJ16, length: 2), "E6 seleção do segmento ativo")
// firstRect: junto do texto marcado, na linha certa, dentro da janela.
let fr = vpJ.firstRect(forCharacterRange: NSRange(location: anchorJ16, length: 2), actualRange: nil)
let frLocal = viewRect(vpJ, fr)
let ox0J = vpJ.gutterWidth + vpJ.textInset - vpJ.frame.minX
check(abs(frLocal.minX - (ox0J + (vpJ.compositionX(0) ?? -99))) < 0.5 && abs(frLocal.maxX - (ox0J + (vpJ.compositionX(2) ?? -99))) < 0.5 && abs(frLocal.minY) < 0.5
      && abs(frLocal.height - vpJ.lineHeight) < 0.5 && wcJ.window!.frame.contains(fr), "E6 firstRect cobre o segmento ativo, na linha e dentro da janela (\(frLocal))")
var after = NSRange()
_ = vpJ.firstRect(forCharacterRange: NSRange(location: anchorJ16 + 1, length: 50), actualRange: &after)
check(after == NSRange(location: anchorJ16 + 1, length: 2), "E6 firstRect corta o intervalo no fim do texto marcado (actualRange \(after))")
// characterIndex: um ponto logo depois do início de "本" é o índice dele.
let ptJ = vpJ.window!.convertToScreen(vpJ.convert(NSRect(x: ox0J + (vpJ.compositionX(1) ?? 0) + 1, y: vpJ.lineHeight / 2, width: 0, height: 0), to: nil)).origin
check(vpJ.characterIndex(for: ptJ) == anchorJ16 + 1, "E6 characterIndex dentro do texto marcado")
// Desenho: a tela com a composição só difere da do texto já confirmado na faixa do sublinhado.
vpJ.blinkTimer?.invalidate(); vpJ.caretOn = true; vpJ.needsDisplay = true; draw(vpJ)
let composingPx = screenPixels(vpJ)!
var confirmedText = beforeJ; confirmedText.insert(contentsOf: Array("日本語".utf8), at: anchorJ)
let (wcK, vpK, _) = openController(write("ime-confirmado.txt", confirmedText))
vpK.applySelection(.caret(anchorJ)); vpK.blinkTimer?.invalidate(); vpK.caretOn = true; vpK.needsDisplay = true; draw(vpK)
let confirmedPx = screenPixels(vpK)!
let scaleJ = Int(vpJ.window!.backingScaleFactor), wJ = Int(vpJ.bounds.width) * scaleJ
var outside = 0, inside = 0, insideTop = Int.max
for i in stride(from: 0, to: min(composingPx.count, confirmedPx.count), by: 4) {
    var d = 0
    for c in 0..<4 { d = max(d, abs(Int(composingPx[i + c]) - Int(confirmedPx[i + c]))) }
    guard d > 1 else { continue }
    let y = (i / 4) / wJ
    if y < Int(vpJ.lineHeight) * scaleJ { inside += 1; insideTop = min(insideTop, y) } else { outside += 1 }
}
check(outside == 0 && inside > 0 && CGFloat(insideTop) / CGFloat(scaleJ) > vpJ.ascent - 1,
      "E6 desenho: texto marcado na posição do texto final; só os sublinhados diferem (\(inside) pixels, abaixo da linha de base), nada fora da linha")
wcK.window?.close()
// Enter: confirma; uma única unidade de desfazer.
vpJ.insertText("日本語", replacementRange: noRange); draw(vpJ)
check(text(docJ) == confirmedText && !vpJ.hasMarkedText() && docJ.selection == .caret(anchorJ + "日本語".utf8.count), "E6 confirmação grava o texto final no núcleo, cursor no fim")
vpJ.undo(nil); draw(vpJ)
check(text(docJ) == beforeJ && docJ.selection == .caret(anchorJ) && !docJ.isModified && docJ.canUndo == undoableBeforeJ, "E6 ⌘Z desfaz a composição inteira de uma vez (sem estados intermediários)")
vpJ.redo(nil); draw(vpJ)
check(text(docJ) == confirmedText, "E6 ⇧⌘Z refaz a composição")
matchesReference(vpJ, "E6 depois da composição")

// 2. Composição sobre uma seleção: substitui; um ⌘Z restaura.
let (wcS, vpS, docS) = openController(write("ime-sel.txt", Array("trocar ESTE texto\n".utf8)))
vpS.applySelection(TextSelection(anchor: 7, head: 11)); draw(vpS)
vpS.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange); draw(vpS)
check(text(docS) == Array("trocar  texto\n".utf8) && vpS.markedRange().location == 7, "E6 compor sobre a seleção a substitui pelo texto marcado")
vpS.setMarkedText("漢", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange)
vpS.insertText("漢", replacementRange: noRange); draw(vpS)
check(text(docS) == Array("trocar 漢 texto\n".utf8), "E6 confirmação no lugar da seleção")
vpS.undo(nil); draw(vpS)
check(text(docS) == Array("trocar ESTE texto\n".utf8) && docS.selection == TextSelection(anchor: 7, head: 11) && !docS.isModified, "E6 ⌘Z restaura o texto e a seleção de antes (uma unidade)")

// 3. Cancelar: nada muda, nada entra no histórico.
let canUndoS = docS.canUndo
vpS.applySelection(.caret(3)); draw(vpS)
vpS.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange); draw(vpS)
vpS.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: noRange); draw(vpS)
check(text(docS) == Array("trocar ESTE texto\n".utf8) && !vpS.hasMarkedText() && !docS.isModified && docS.canUndo == canUndoS, "E6 cancelar a composição não altera o documento nem o histórico")

// 4. Tecla morta (⌥E, E) e acento por pressão prolongada.
vpS.applySelection(.caret(0)); draw(vpS)
vpS.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange); draw(vpS)
vpS.insertText("é", replacementRange: noRange); draw(vpS)
check(text(docS) == Array("étrocar ESTE texto\n".utf8), "E6 tecla morta: ´ marcado e depois é")
vpS.undo(nil); draw(vpS)
check(text(docS) == Array("trocar ESTE texto\n".utf8), "E6 tecla morta: um ⌘Z")
vpS.applySelection(.caret(0)); draw(vpS)
vpS.insertText("e", replacementRange: noRange)
vpS.insertText("é", replacementRange: NSRange(location: 0, length: 1)); draw(vpS)
check(text(docS) == Array("étrocar ESTE texto\n".utf8) && docS.selection == .caret(2), "E6 pressão prolongada: é substitui o e digitado")

// 5. Intervalo de substituição pedido durante a composição (o marcado inteiro e um caractere antes).
vpS.applySelection(.caret(docS.byteLength - 1)); draw(vpS)
vpS.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0), replacementRange: noRange)
vpS.setMarkedText("X", selectedRange: NSRange(location: 1, length: 0), replacementRange: vpS.markedRange())
check(text(docS) == Array("étrocar ESTE texto\n".utf8) && vpS.composition?.text == "X", "E6 setMarkedText trocando o próprio texto marcado")
let m = vpS.markedRange()
vpS.insertText("Y", replacementRange: NSRange(location: m.location - 1, length: m.length + 1)); draw(vpS)
check(text(docS) == Array("étrocar ESTE textY\n".utf8), "E6 insertText trocando o texto marcado e um caractere antes dele")

// 6. Um comando que o método de entrada não tratou confirma antes de agir; desfazer descarta.
vpS.applySelection(.caret(0)); draw(vpS)
vpS.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange)
vpS.doCommand(by: #selector(NSResponder.moveRight(_:)))
check(text(docS).starts(with: Array("かé".utf8)) && !vpS.hasMarkedText() && docS.selection == .caret("かé".utf8.count), "E6 comando durante a composição: confirma e depois move")
let beforeUndoDiscard = text(docS)
vpS.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange)
vpS.undo(nil); draw(vpS)
check(!vpS.hasMarkedText() && text(docS) != beforeUndoDiscard && !text(docS).contains(Array("に".utf8)), "E6 ⌘Z durante a composição descarta o texto marcado e desfaz a última unidade")
wcS.window?.close()

// 7. Salvar confirma o texto marcado (o arquivo recebe o que está na tela).
let saveURL = write("ime-salvar.txt", Array("abc\n".utf8))
let (wcSave, vpSave, docSave) = openController(saveURL)
vpSave.applySelection(.caret(3))
vpSave.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
var savedOK = false
wcSave.save { savedOK = $0 }
check(savedOK && !vpSave.hasMarkedText() && (try? Data(contentsOf: saveURL)) == Data("abc日本\n".utf8) && !docSave.isModified, "E6 salvar confirma a composição e grava o texto")
wcSave.window?.close()

// 8. Linha longa com rolagem horizontal: o texto marcado e a janela de candidatos acompanham.
let (wcL6, vpL6, docL6) = openController(write("ime-longa.txt", Array(("antes\n" + longE5 + "\ndepois\n").utf8)))
let midL6 = 6 + characterBoundaries(longE5)[longE5.count / 2]
vpL6.applySelection(.caret(midL6)); draw(vpL6)
for _ in 0..<50 { vpL6.needsDisplay = true; draw(vpL6); if !vpL6.lastFrame.deferred { break } }
vpL6.setMarkedText(clauses([("にほん", true)]), selectedRange: NSRange(location: 3, length: 0), replacementRange: noRange); draw(vpL6)
let frL = vpL6.firstRect(forCharacterRange: vpL6.markedRange(), actualRange: nil)
let visibleL = vpL6.window!.convertToScreen(vpL6.convert(vpL6.bounds, to: nil))
let caretL = viewRect(vpL6, frL)
check(visibleL.contains(NSPoint(x: frL.minX, y: frL.midY)) && visibleL.contains(NSPoint(x: frL.maxX, y: frL.midY)) && abs(caretL.minY - (vpL6.lineHeight - vpL6.frame.minY.truncatingRemainder(dividingBy: 1))) < vpL6.lineHeight,
      "E6 linha longa com rolagem: firstRect do texto marcado visível na janela (\(Int(frL.minX))…\(Int(frL.maxX)))")
check(vpL6.frame.minX > 1000, "E6 linha longa: a vista está rolada na horizontal (\(Int(vpL6.frame.minX)) pt)")
vpL6.insertText("日本", replacementRange: noRange); draw(vpL6)
var longConfirmed = Array(("antes\n" + longE5 + "\ndepois\n").utf8)
longConfirmed.insert(contentsOf: Array("日本".utf8), at: midL6)
check(text(docL6) == longConfirmed, "E6 linha longa: confirmação no ponto certo, bytes exatos")
segmentsAgreeIn(vpL6, docL6, "E6 linha longa: segmentos depois da confirmação iguais a uma medição nova")
wcL6.window?.close()

// 9. Custo de uma atualização do texto marcado até o desenho (informativo).
let (wcP6, vpP6, _) = openController(oneMiBForIME)
vpP6.applySelection(.caret(4096 * 47 + 20)); draw(vpP6)
var imeTimes: [Double] = []
let kana = ["に", "にほ", "にほん", "にほんご", "日本語", "日本語を", "日本語をか", "日本語を書", "日本語を書く"]
for round in 0..<40 {
    for (i, k) in kana.enumerated() {
        pump(1.0 / 60) // ritmo de digitação a 60 Hz, como no benchmark de teclas
        let t = CACurrentMediaTime()
        vpP6.setMarkedText(k, selectedRange: NSRange(location: k.utf16.count, length: 0), replacementRange: noRange)
        draw(vpP6)
        imeTimes.append(CACurrentMediaTime() - t)
        _ = i
    }
    vpP6.insertText("日本語を書く", replacementRange: noRange)
    if round % 10 == 9 { vpP6.undo(nil) }
}
imeTimes.sort()
print(String(format: "     texto marcado → desenho, a 60 Hz (1 MiB, %d atualizações): p50 %.2f ms, p95 %.2f ms, p99 %.2f ms", imeTimes.count, imeTimes[imeTimes.count / 2] * 1000, imeTimes[imeTimes.count * 95 / 100] * 1000, imeTimes[imeTimes.count * 99 / 100] * 1000))
wcP6.window?.close()

print("\nE3+E4+E5+E6: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
