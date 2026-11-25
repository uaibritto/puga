// Bloco 7, N3: símbolos do documento na janela real (DocumentWindowController,
// TextViewport, núcleo). O menu é montado e capturado (sem abrir na tela) para conferir
// itens, níveis, ícones, rótulos de acessibilidade e a ida ao símbolo.

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-b7-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }

func write(_ name: String, _ text: String) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data(text.utf8).write(to: url)
    return url
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.mainMenu = nil
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

@MainActor
func pump(_ seconds: Double = 0.02) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

@MainActor
func openController(_ url: URL) -> (DocumentWindowController, TextViewport, EditorDocument) {
    let wc = DocumentWindowController()
    wc.open(url: url)
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    pump()
    return (wc, vp, vp.document!)
}

@MainActor
func settle(_ vp: TextViewport, timeout: Double = 30) {
    let end = Date().addingTimeInterval(timeout)
    pump()
    while let s = vp.syntax, !s.isIdle, Date() < end { pump(0.005) }
    pump()
}

/// Pede a lista e espera o menu montado.
@MainActor
func symbolsMenu(_ wc: DocumentWindowController, timeout: Double = 30) -> DocumentWindowController.SymbolsMenu? {
    var got: DocumentWindowController.SymbolsMenu?
    wc.symbolsMenuPresenter = { got = $0 }
    wc.showDocumentSymbols(nil)
    let end = Date().addingTimeInterval(timeout)
    while got == nil, Date() < end { pump(0.002) }
    return got
}

func lineCol(_ text: String, byte: Int) -> (Int, Int) {
    let before = Array(text.utf8)[..<byte]
    let line = before.filter { $0 == 10 }.count
    let lastNL = before.lastIndex(of: 10).map { $0 + 1 } ?? 0
    return (line, byte - lastNL)
}

// ───── 1. Menu principal e atalho ─────

let edit = app.mainMenu?.items.first { $0.submenu?.title == "Editar" }?.submenu
let symItem = edit?.items.first { $0.action == #selector(DocumentWindowController.showDocumentSymbols(_:)) }
let goLine = edit?.items.firstIndex { $0.action == #selector(DocumentWindowController.goToLine(_:)) }
check(symItem?.title == "Símbolos do documento…" && symItem?.keyEquivalent == "6" && symItem?.keyEquivalentModifierMask == [.control],
      "B7 Editar > Símbolos do documento…, ⌃6")
check(goLine != nil && edit?.items.firstIndex(of: symItem!) == goLine! + 1, "B7 logo depois de \"Ir para a linha…\"")

// ───── 2. Conteúdo do menu, nível, ícones, acessibilidade, símbolo atual ─────

let source = """
// Exemplo\r
struct Ponto { x: f64 }\r
\r
impl Ponto {\r
\tpub fn novo(x: f64) -> Self { Ponto { x } }\r
\tfn café(&self) -> f64 {\r
\t\tself.x\r
\t}\r
}\r
\r
mod útil {\r
    pub fn ajuda() {}\r
}\r
\r
fn main() {}\r

"""
let (wc, vp, doc) = openController(write("exemplo.rs", source))
settle(vp)
check(wc.validateMenuItem(symItem!), "B7 item habilitado num arquivo .rs")
// Cursor dentro de `café` (na linha `self.x`).
let caretByte = source.utf8.count - Array(source.utf8).reversed().firstIndex(of: UInt8(ascii: "x"))! - 1 - "\r\n\t}\r\n}\r\n\r\nmod útil {\r\n    pub fn ajuda() {}\r\n}\r\n\r\nfn main() {}\r\n".utf8.count + 0
let selfX = Array(source.utf8).indices.first { i in Array(source.utf8)[i...].starts(with: Array("self.x".utf8)) }!
vp.applySelection(.caret(selfX + 2))
let built = symbolsMenu(wc)
let items = built?.menu.items ?? []
check(items.map(\.title) == ["Ponto", "impl Ponto", "novo", "café", "útil", "ajuda", "main"], "B7 itens em ordem (\(items.map(\.title)))")
check(items.map(\.indentationLevel) == [0, 0, 1, 1, 0, 1, 0], "B7 recuo por nível (\(items.map(\.indentationLevel)))")
check(items.allSatisfy { $0.image != nil && $0.isEnabled && $0.action == #selector(DocumentWindowController.goToSymbol(_:)) }, "B7 ícone do sistema e ação em cada item")
check(items.map { $0.accessibilityLabel() ?? "" } == ["struct Ponto", "bloco impl impl Ponto", "método novo", "método café", "módulo útil", "função ajuda", "função main"],
      "B7 rótulo de acessibilidade com o tipo (\(items.map { $0.accessibilityLabel() ?? "" }))")
check(built?.current?.title == "café", "B7 o menu abre posicionado no símbolo que contém o cursor (\(built?.current?.title ?? "nenhum"))")
check(items.first?.toolTip == "Struct, linha 2" && items.first { $0.title == "café" }?.toolTip == "Método, linha 6", "B7 dica com o tipo e a linha")

// ───── 3. Ir ao símbolo: cursor no nome (Unicode, CRLF, tabulação), linha visível ─────

vp.applySelection(.caret(0))
let cafe = items.first { $0.title == "café" }!
wc.goToSymbol(cafe)
let cafeByte = Array(source.utf8).indices.first { i in Array(source.utf8)[i...].starts(with: Array("café".utf8)) }!
check(doc.selection == .caret(cafeByte), "B7 escolher leva o cursor ao início do nome (byte \(doc.selection.head), esperado \(cafeByte))")
let (cl, _) = lineCol(source, byte: cafeByte)
check(vp.selectedRange() == NSRange(location: doc.utf16(ofByte: cafeByte), length: 0), "B7 posição em UTF-16 na acessibilidade")
check(wc.window?.firstResponder === vp, "B7 o foco volta ao texto")
let visTop = Int(vp.frame.minY / vp.lineHeight), visBottom = Int((vp.frame.maxY) / vp.lineHeight)
check(cl >= visTop && cl <= visBottom, "B7 a linha do símbolo está visível")
let util = items.first { $0.title == "útil" }!
wc.goToSymbol(util)
check(String(decoding: Array(source.utf8)[doc.selection.head..<(doc.selection.head + "útil".utf8.count)], as: UTF8.self) == "útil", "B7 nome com acento")

// Revisão antiga: um item montado antes de uma edição não move o cursor.
let staleMenu = symbolsMenu(wc)!
_ = vp.document!.replaceSelection(with: "x")
vp.didEdit(nil)
let before = doc.selection
wc.goToSymbol(staleMenu.menu.items.first { $0.title == "main" }!)
check(doc.selection == before, "B7 posição de outra revisão nunca é usada")
_ = doc.undo().map { vp.didChange($0) }
settle(vp)

// ───── 4. Texto muda entre o pedido e a resposta ─────

var raced: DocumentWindowController.SymbolsMenu?
wc.symbolsMenuPresenter = { raced = $0 }
wc.showDocumentSymbols(nil)
vp.applySelection(.caret(0))
vp.insertText("fn novo_no_topo() {}\n", replacementRange: NSRange(location: NSNotFound, length: 0)) // antes da resposta
let raceEnd = Date().addingTimeInterval(10)
while raced == nil, Date() < raceEnd { pump(0.002) }
let racedItems = raced?.menu.items ?? []
let text2 = String(decoding: doc.contents, as: UTF8.self)
let allExact = racedItems.allSatisfy { item in
    guard let t = item.representedObject as? SymbolTarget else { return false }
    return t.revision == doc.revision && (t.symbol.kind == .implementation || String(decoding: Array(text2.utf8)[t.symbol.nameRange], as: UTF8.self) == t.symbol.label)
}
check(racedItems.first?.title == "novo_no_topo" && allExact, "B7 edição durante o pedido: a lista é da revisão atual, com posições exatas")
wc.window?.close()

// ───── 5. Sem destaque, vazio, modo janela, texto não reconhecido ─────

let (wcT, _, _) = openController(write("notas.txt", source))
check(!wcT.validateMenuItem(symItem!), "B7 arquivo sem destaque (.txt): item desabilitado")
wcT.window?.close()

func onlyMessage(_ m: DocumentWindowController.SymbolsMenu?) -> String? {
    guard let m, m.menu.items.count == 1, !m.menu.items[0].isEnabled, m.menu.items[0].action == nil else { return nil }
    return m.menu.items[0].title
}
let (wcE, vpE, _) = openController(write("vazio.rs", "// nada aqui\n"))
settle(vpE)
check(onlyMessage(symbolsMenu(wcE)) == "Nenhum símbolo neste arquivo.", "B7 arquivo sem símbolos: mensagem, sem itens")
wcE.window?.close()

let limit = (192 << 20) / 47
var big = ""
let unit = "fn f() {}\n"
while big.utf8.count < limit + 100_000 { big += unit }
let (wcB, vpB, docB) = openController(write("grande.rs", big))
settle(vpB)
let bigMsg = onlyMessage(symbolsMenu(wcB))
check(docB.highlightMode == .windowTooLarge && bigMsg == "Lista de símbolos indisponível: arquivo grande demais para análise completa.",
      "B7 modo janela: lista indisponível, explicada (“\(bigMsg ?? "-")”)")
wcB.window?.close()

let (wcU, vpU, _) = openController(write("estranho.rs", String(repeating: "@@ ## $$ ~~ ", count: 400)))
settle(vpU)
check(onlyMessage(symbolsMenu(wcU)) == "Lista de símbolos indisponível: o texto não foi reconhecido como Rust.", "B7 texto não reconhecido: lista indisponível, explicada")
wcU.window?.close()

// ───── 6. A ação do menu chega ao controlador pela cadeia de respostas ─────
// (O caminho real do teclado, ⌃6 pelo menu principal, fica para a validação manual:
// este app de teste roda como acessório, e a janela não vira a principal.)

let (wcK, vpK, _) = openController(write("atalho.rs", "fn a() {}\nfn b() {}\n"))
settle(vpK)
var viaChain: DocumentWindowController.SymbolsMenu?
wcK.symbolsMenuPresenter = { viaChain = $0 }
let handled = vpK.tryToPerform(#selector(DocumentWindowController.showDocumentSymbols(_:)), with: symItem)
let chainEnd = Date().addingTimeInterval(5)
while viaChain == nil, Date() < chainEnd { pump(0.002) }
check(handled && viaChain?.menu.items.map(\.title) == ["a", "b"], "B7 a ação do item, a partir do texto, chega ao controlador da janela")
wcK.window?.close()

// ───── 7. Tempo do pedido até o menu montado (informativo; a meta é do relatório) ─────

let corpus = try! fm.contentsOfDirectory(atPath: "core/src").filter { $0.hasSuffix(".rs") }.sorted()
    .map { try! String(contentsOfFile: "core/src/\($0)", encoding: .utf8) }.joined()
func rust(_ n: Int) -> String {
    var t = String(repeating: corpus, count: n / corpus.utf8.count + 1)
    var cut = t.utf8.index(t.utf8.startIndex, offsetBy: n)
    while !t.isCharacterBoundary(cut) { cut = t.utf8.index(before: cut) }
    t = String(t[..<cut])
    return String(t[...t.lastIndex(of: "\n")!])
}
extension String {
    func isCharacterBoundary(_ i: String.Index) -> Bool { i.samePosition(in: unicodeScalars) != nil }
}
for (name, size) in [("1 MiB", 1 << 20), ("~4 MiB", limit - (64 << 10))] {
    let (wcM, vpM, _) = openController(write("medida-\(size).rs", rust(size)))
    settle(vpM)
    var times: [Double] = []
    var count = 0
    var buildTimes: [Double] = []
    for _ in 0..<10 {
        let t0 = CACurrentMediaTime()
        guard let m = symbolsMenu(wcM) else { break }
        times.append((CACurrentMediaTime() - t0) * 1000)
        count = m.menu.items.count
        // Só a montagem do menu (mesma lista).
        let t1 = CACurrentMediaTime()
        _ = wcM.buildSymbolsMenu(.symbols(m.menu.items.compactMap { ($0.representedObject as? SymbolTarget)?.symbol }), document: vpM.document!)
        buildTimes.append((CACurrentMediaTime() - t1) * 1000)
    }
    times.sort(); buildTimes.sort()
    if times.isEmpty {
        check(false, "B7 medição \(name): sem resposta")
    } else {
        print(String(format: "     \(name): \(count) símbolos; pedido → menu montado p50 %.1f ms, máx %.1f ms; só montar o menu p50 %.1f ms",
                     times[times.count / 2], times.last!, buildTimes[buildTimes.count / 2]))
    }
    wcM.window?.close()
}

print("\nB7 (N3): \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
