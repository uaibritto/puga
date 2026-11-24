// Bloco 5: operações de linha (mover, duplicar, apagar), em janelas de verdade.
// Pelos itens do menu Editar > Linhas: as linhas abrangidas pela seleção, uma unidade de
// desfazer por operação, CRLF e última linha sem quebra, e o custo em 100 MiB.

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

@MainActor
func pump(_ seconds: Double = 0.03) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("puga-linhas-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)

@MainActor
func write(_ name: String, _ text: String) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data(text.utf8).write(to: url)
    return url
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
delegate.recoveryDirectory = dir.appendingPathComponent("Recovery")
delegate.recentURLs = { [] }
delegate.noteRecent = { _ in }
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

@MainActor
func open(_ name: String, _ text: String) -> (DocumentWindowController, TextViewport) {
    let wc = delegate.open(url: write(name, text))!
    let vp = wc.textView.viewport
    wc.window?.makeFirstResponder(vp)
    pump()
    return (wc, vp)
}

@MainActor
func contents(_ vp: TextViewport) -> String { String(decoding: vp.document?.contents ?? Data(), as: UTF8.self) }

// ───── 1. Menu Editar > Linhas ─────
let editMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Editar" }?.submenu
let linesMenu = editMenu?.items.first { $0.title == "Linhas" }?.submenu
@MainActor
func item(_ title: String) -> NSMenuItem? { linesMenu?.items.first { $0.title == title } }
@MainActor
func shortcut(_ i: NSMenuItem?) -> String {
    guard let i else { return "" }
    var s = ""
    if i.keyEquivalentModifierMask.contains(.option) { s += "⌥" }
    if i.keyEquivalentModifierMask.contains(.shift) { s += "⇧" }
    return s + "⌘" + i.keyEquivalent.uppercased()
}
let up = item("Mover linha para cima"), down = item("Mover linha para baixo"), dup = item("Duplicar linha"), del = item("Apagar linha")
check(shortcut(up) == "⌥⌘[" && shortcut(down) == "⌥⌘]" && shortcut(dup) == "⌘D" && shortcut(del) == "⇧⌘K", "Editar > Linhas: ⌥⌘[, ⌥⌘], ⌘D, ⇧⌘K")
let (wc0, vp0) = open("menu.txt", "a\n")
check([up, down, dup, del].allSatisfy { $0?.action != nil && vp0.responds(to: $0!.action!) && vp0.validateMenuItem($0!) },
      "os itens chegam à área de texto pela cadeia de respostas e ficam habilitados")
wc0.window?.close()

/// Aciona o item do menu como o AppKit faz (ação na área de texto, com o item como remetente).
@MainActor
func run(_ i: NSMenuItem?, _ vp: TextViewport) {
    _ = vp.perform(i!.action!, with: i)
    pump()
}

// ───── 2. Mover ─────
do {
    let original = "fn a() {\n    um();\n    dois();\n    três();\n}\n"
    let (wc, vp) = open("mover.rs", original)
    let doc = vp.document!
    let dois = (original as NSString).range(of: "dois").location
    vp.applySelection(.caret(original.utf8.distance(from: original.utf8.startIndex, to: original.index(original.startIndex, offsetBy: dois)) + 2))
    run(up, vp)
    check(contents(vp) == "fn a() {\n    dois();\n    um();\n    três();\n}\n" && doc.line(ofByte: doc.selection.head) == 1, "⌥⌘[: a linha sobe e o cursor vai junto")
    run(down, vp); run(down, vp)
    check(contents(vp) == "fn a() {\n    um();\n    três();\n    dois();\n}\n" && doc.line(ofByte: doc.selection.head) == 3, "⌥⌘] duas vezes: desce duas linhas")
    vp.undo(nil)
    check(contents(vp) == "fn a() {\n    um();\n    dois();\n    três();\n}\n", "⌘Z desfaz um movimento inteiro")
    vp.redo(nil)
    check(contents(vp) == "fn a() {\n    um();\n    três();\n    dois();\n}\n" && doc.line(ofByte: doc.selection.head) == 3, "⇧⌘Z refaz, com o cursor na linha movida")
    vp.undo(nil); vp.undo(nil); vp.undo(nil)
    check(contents(vp) == original && !(wc.window?.isDocumentEdited ?? true), "três ⌘Z: original, sem alterações")
    // Bloco de várias linhas.
    vp.applySelection(TextSelection(anchor: doc.lineStartByte(1) + 2, head: doc.lineStartByte(2) + 3))
    run(up, vp)
    check(contents(vp) == "    um();\n    dois();\nfn a() {\n    três();\n}\n" && doc.line(ofByte: doc.selection.anchor) == 0 && doc.line(ofByte: doc.selection.head) == 1,
          "bloco de duas linhas sobe inteiro; a seleção continua cobrindo as duas")
    run(up, vp)
    check(contents(vp) == "    um();\n    dois();\nfn a() {\n    três();\n}\n", "na primeira linha: nada muda")
    vp.undo(nil)
    // Depois de mover, Tab em bloco e digitação continuam normais.
    vp.applySelection(TextSelection(anchor: doc.lineStartByte(1), head: doc.lineStartByte(2) + 3))
    run(down, vp)
    vp.insertTab(nil)
    check(contents(vp) == "fn a() {\n    três();\n        um();\n        dois();\n}\n", "mover e depois Tab: o bloco movido é indentado")
    vp.undo(nil); vp.undo(nil)
    check(contents(vp) == original, "⌘Z, ⌘Z: original")
    wc.window?.close()
}

// ───── 3. Duplicar e apagar ─────
do {
    let original = "um\r\ndois\r\ntrês"
    let (wc, vp) = open("crlf.txt", original)
    let doc = vp.document!
    vp.applySelection(.caret(doc.lineStartByte(2) + 1))
    run(up, vp)
    check(contents(vp) == "um\r\ntrês\r\ndois", "CRLF: os terminadores ficam no lugar; a última linha continua sem quebra")
    vp.undo(nil)
    vp.applySelection(.caret(doc.lineStartByte(2) + 1))
    run(dup, vp)
    check(contents(vp) == "um\r\ndois\r\ntrês\r\ntrês" && doc.line(ofByte: doc.selection.head) == 3, "⌘D na última linha: cópia com CRLF, cursor na cópia")
    vp.undo(nil)
    vp.applySelection(.caret(doc.lineStartByte(1) + 2))
    run(del, vp)
    check(contents(vp) == "um\r\ntrês" && doc.selection == .caret(doc.lineStartByte(1) + 2), "⇧⌘K: a linha some com o terminador; o cursor fica na mesma coluna da seguinte")
    run(del, vp)
    check(contents(vp) == "um", "⇧⌘K na última linha: some a quebra de antes")
    vp.undo(nil); vp.undo(nil)
    check(contents(vp) == original, "⌘Z, ⌘Z: original")
    wc.window?.close()

    let (wb, vb) = open("bloco.txt", "a\nb\nc\nd\n")
    let db = vb.document!
    vb.applySelection(TextSelection(anchor: db.lineStartByte(1), head: db.lineStartByte(3)))
    run(dup, vb)
    check(contents(vb) == "a\nb\nc\nb\nc\nd\n" && db.selection == TextSelection(anchor: db.lineStartByte(3), head: db.lineStartByte(5)), "⌘D num bloco: a cópia entra embaixo e fica selecionada")
    run(del, vb)
    check(contents(vb) == "a\nb\nc\nd\n", "⇧⌘K no bloco copiado: volta ao texto de antes")
    vb.applySelection(TextSelection(anchor: 0, head: db.byteLength))
    run(del, vb)
    check(contents(vb) == "" && db.byteLength == 0, "selecionar tudo e ⇧⌘K: documento vazio")
    vb.undo(nil)
    check(contents(vb) == "a\nb\nc\nd\n", "⌘Z: tudo de volta")
    wb.window?.close()
}

// ───── 4. 100 MiB ─────
do {
    let line = "let valor = ação + 1; // 日本 🙂\n"
    let big = String(repeating: line, count: (100 << 20) / line.utf8.count)
    let (wc, vp) = open("grande.txt", big)
    let doc = vp.document!
    let mid = doc.lineCount / 2
    vp.applySelection(.caret(doc.lineStartByte(mid) + 3))
    var times: [Double] = []
    for i in [up, down, dup, del] {
        let t0 = CACurrentMediaTime()
        _ = vp.perform(i!.action!, with: i)
        vp.displayIfNeeded()
        CATransaction.flush()
        times.append((CACurrentMediaTime() - t0) * 1000)
        pump()
    }
    check(contents(vp).utf8.count == big.utf8.count, String(format: "100 MiB, no meio: mover ↑ %.1f ms, mover ↓ %.1f ms, duplicar %.1f ms, apagar %.1f ms (com o desenho); tamanho de volta ao original", times[0], times[1], times[2], times[3]))
    wc.window?.close()
}

// ───── 5. Correções da L1: privacidade do Colar e Enter em documentos grandes ─────

/// Área de transferência própria com o texto entregue sob demanda: cada leitura do
/// conteúdo passa pelo provedor e é contada (a abertura do menu não pode ler nada).
final class CountingProvider: NSObject, NSPasteboardItemDataProvider {
    nonisolated(unsafe) var reads = 0
    let text: String
    init(_ text: String) { self.text = text }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        reads += 1
        item.setString(text, forType: type)
    }
}
do {
    let (wc, vp) = open("colar.txt", "abc\n")
    let board = NSPasteboard(name: NSPasteboard.Name("puga-colar-\(ProcessInfo.processInfo.processIdentifier)"))
    board.clearContents()
    let provider = CountingProvider("colado")
    let pbItem = NSPasteboardItem()
    pbItem.setDataProvider(provider, forTypes: [.string])
    board.writeObjects([pbItem])
    vp.pasteboard = board
    let pasteItem = (NSApp.mainMenu?.items.first { $0.submenu?.title == "Editar" }?.submenu)?.items.first { $0.action == #selector(TextViewport.paste(_:)) }
    let enabled = pasteItem.map { vp.validateMenuItem($0) } ?? false
    check(enabled && provider.reads == 0, "abrir o menu Editar (validar \"Colar\") não lê o conteúdo da área de transferência (\(provider.reads) leituras)")
    let emptyBoard = NSPasteboard(name: NSPasteboard.Name("puga-vazia-\(ProcessInfo.processInfo.processIdentifier)"))
    emptyBoard.clearContents()
    vp.pasteboard = emptyBoard
    check(pasteItem.map { !vp.validateMenuItem($0) } ?? false, "área de transferência sem texto: \"Colar\" desabilitado")
    vp.pasteboard = board
    vp.applySelection(.caret(3))
    vp.paste(nil)
    pump()
    check(contents(vp) == "abccolado\n" && provider.reads == 1, "Colar lê a área de transferência uma vez e cola o texto")
    vp.applySelection(TextSelection(anchor: 0, head: 3))
    vp.copy(nil)
    check(board.string(forType: .string) == "abc", "Copiar continua funcionando")
    vp.cut(nil)
    check(contents(vp) == "colado\n", "Recortar continua funcionando")
    board.releaseGlobally()
    emptyBoard.releaseGlobally()
    wc.window?.close()
}

/// Enter no meio de um documento: tempo (edição + desenho) e o texto inserido.
@MainActor
func enterTimes(_ name: String, _ text: String, line: Int, repeats: Int = 5) -> (times: [Double], inserted: String) {
    let (wc, vp) = open(name, text)
    let doc = vp.document!
    vp.applySelection(.caret(doc.lineStartByte(line) + 1))
    var times: [Double] = []
    var inserted = ""
    for _ in 0..<repeats {
        let before = doc.byteLength
        let t0 = CACurrentMediaTime()
        vp.insertNewline(nil)
        vp.displayIfNeeded()
        CATransaction.flush()
        times.append((CACurrentMediaTime() - t0) * 1000)
        let head = doc.selection.head
        inserted = String(decoding: doc.contents.subdata(in: (head - (doc.byteLength - before))..<head), as: UTF8.self)
        pump()
    }
    wc.window?.close()
    return (times, inserted)
}
do {
    let lf = "linha de texto comum com ação 日本\n"
    let crlf = "linha de texto comum com ação 日本\r\n"
    let oneLF = String(repeating: lf, count: (1 << 20) / lf.utf8.count)
    let bigLF = String(repeating: lf, count: (100 << 20) / lf.utf8.count)
    let bigCRLF = String(repeating: crlf, count: (100 << 20) / crlf.utf8.count)
    let mixed = String(repeating: lf, count: 500) + String(repeating: crlf, count: 500)
    let r1 = enterTimes("enter-1mib.txt", oneLF, line: 1000)
    let r100 = enterTimes("enter-100mib.txt", bigLF, line: 1_000_000)
    let rCR = enterTimes("enter-100mib-crlf.txt", bigCRLF, line: 1_000_000)
    let rMix = enterTimes("enter-misto.txt", mixed, line: 700)
    let med = { (v: [Double]) in v.sorted()[v.count / 2] }
    print(String(format: "     Enter (mediana de 5, edição + desenho): 1 MiB %.2f ms; 100 MiB LF %.2f ms; 100 MiB CRLF %.2f ms; misto %.2f ms; primeiro Enter em 100 MiB %.2f ms",
                 med(r1.times), med(r100.times), med(rCR.times), med(rMix.times), r100.times[0]))
    check(r1.inserted == "\n" && r100.inserted == "\n" && rCR.inserted == "\r\n" && rMix.inserted == "\n",
          "regra do terminador preservada: LF → \\n, só CRLF → \\r\\n, misto → \\n")
    check(med(r100.times) < 20 && med(rCR.times) < 20, String(format: "Enter em 100 MiB sem percorrer o documento: mediana %.2f ms (LF) e %.2f ms (CRLF)", med(r100.times), med(rCR.times)))
}

for wc in delegate.controllers { wc.window?.close() }
pump()
try? fm.removeItem(at: dir)
print("\nLinhas: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
