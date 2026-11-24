// Bloco 4, D4: conveniências de edição, em janelas de verdade.
// Enter repete a indentação; Tab e ⇧Tab em bloco (decisão do fundador: todas as linhas
// abrangidas pela seleção, uma unidade de desfazer, seleção cobrindo as linhas);
// detecção de tabs ou espaços e da largura; ⌘L; linha, coluna e seleção na barra de
// estado, contadas por caractere.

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
let dir = fm.temporaryDirectory.appendingPathComponent("orka-d4-\(ProcessInfo.processInfo.processIdentifier)")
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

/// Byte de `needle` (primeira ocorrência) no texto do documento.
@MainActor
func byte(_ vp: TextViewport, _ needle: String) -> Int {
    let t = contents(vp)
    return t.utf8.distance(from: t.utf8.startIndex, to: t.range(of: needle)!.lowerBound)
}

// ───── 1. Enter repete a indentação ─────
do {
    let (wc, vp) = open("enter.txt", "fn a() {\n\t  let x = 1;\n    espaços\n}\n")
    vp.applySelection(.caret(byte(vp, ";") + 1))
    vp.insertNewline(nil)
    check(contents(vp).hasPrefix("fn a() {\n\t  let x = 1;\n\t  \n"), "Enter repete exatamente a indentação (tab + 2 espaços)")
    vp.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
    vp.undo(nil); vp.undo(nil)
    check(contents(vp) == "fn a() {\n\t  let x = 1;\n    espaços\n}\n", "um ⌘Z tira a quebra e a indentação juntas")
    vp.applySelection(.caret(byte(vp, "espaços")))
    vp.insertNewline(nil)
    check(contents(vp).contains("\n    \n    espaços"), "Enter com 4 espaços: a nova linha começa com 4 espaços")
    vp.undo(nil)
    vp.applySelection(.caret(byte(vp, "    espaços") + 2))
    vp.insertNewline(nil)
    check(contents(vp).contains("\n  \n    espaços"), "Enter no meio da indentação: repete só até o cursor (os espaços depois dele descem com o texto)")
    vp.undo(nil)
    vp.applySelection(.caret(byte(vp, "fn") ))
    vp.insertNewline(nil)
    check(contents(vp).hasPrefix("\nfn a()"), "linha sem indentação: só a quebra")
    wc.window?.close()
    let (wc2, vp2) = open("crlf.txt", "a\r\n  b\r\n")
    vp2.applySelection(.caret(byte(vp2, "b") + 1))
    vp2.insertNewline(nil)
    check(contents(vp2) == "a\r\n  b\r\n  \r\n", "CRLF: a quebra é CRLF e a indentação se repete")
    wc2.window?.close()
}

// ───── 1b. Pelo caminho real da janela (validação manual da D4) ─────
// Janela inativa (como ao voltar de outro app): o primeiro clique posiciona o cursor e
// o Return chega como evento de teclado (keyDown → interpretKeyEvents → insertNewline).
@MainActor
func click(_ wc: DocumentWindowController, line: Int, column: Int? = nil) {
    let vp = wc.textView.viewport
    let doc = vp.document!
    let x: CGFloat
    if let column {
        let start = doc.lineStartByte(line)
        x = vp.caretRect(at: start + column).minX + 1
    } else {
        x = vp.bounds.maxX - 20 // bem à direita do fim da linha
    }
    let y = CGFloat(line) * vp.lineHeight + vp.lineHeight / 2 - vp.frame.minY
    let p = vp.convert(NSPoint(x: x, y: y), to: nil)
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        wc.window!.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: wc.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }
    pump()
}
@MainActor
func key(_ wc: DocumentWindowController, _ code: UInt16, _ chars: String) {
    wc.window!.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: wc.window!.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!)
    pump()
}
let cr = String(UnicodeScalar(13))
do {
    let original = "fn exemplo() {\n    let a = 1;\n    if a > 0 {\n        println!(\"ação 🙂\");\n    }\n}\n"
    let (wc, vp) = open("real-espacos.rs", original)
    vp.applySelection(.caret(0))
    wc.window?.orderBack(nil)
    check(!(wc.window?.isKeyWindow ?? true) && vp.acceptsFirstMouse(for: nil), "janela inativa: o texto aceita o primeiro clique")
    click(wc, line: 2)
    let endOfIf = byte(vp, "if a > 0 {") + "if a > 0 {".utf8.count
    check(vp.document!.selection == .caret(endOfIf), "o primeiro clique numa janela inativa leva o cursor ao fim da linha clicada")
    key(wc, 36, cr)
    check(contents(vp) == "fn exemplo() {\n    let a = 1;\n    if a > 0 {\n        \n        println!(\"ação 🙂\");\n    }\n}\n" && vp.document!.selection == .caret(endOfIf + 9),
          "Return de verdade depois de \"    if a > 0 {\": a nova linha começa com 8 espaços (um nível a mais) e o cursor fica depois deles")
    key(wc, 7, "x")
    check(contents(vp).contains("if a > 0 {\n        x\n"), "o que se digita em seguida entra depois da indentação")
    vp.undo(nil); vp.undo(nil)
    check(contents(vp) == original, "⌘Z: tira o x; outro ⌘Z tira a quebra e a indentação juntas")
    click(wc, line: 1, column: 2)
    key(wc, 36, cr)
    check(contents(vp).hasPrefix("fn exemplo() {\n  \n    let a"), "Return com o cursor no meio da indentação (clique na coluna 3): repete só até o cursor")
    vp.undo(nil)
    wc.window?.close()

    let (wt, vt) = open("real-tabs.c", "int a() {\n\tif (x) {\n\t\ty();\n\t}\n}\n")
    wt.window?.orderBack(nil)
    click(wt, line: 2)
    key(wt, 36, cr)
    check(contents(vt) == "int a() {\n\tif (x) {\n\t\ty();\n\t\t\n\t}\n}\n", "Return de verdade com tabs: repete os dois tabs")
    vt.undo(nil)
    check(contents(vt) == "int a() {\n\tif (x) {\n\t\ty();\n\t}\n}\n", "⌘Z: original")
    wt.window?.close()

    let (wr, vr) = open("real-crlf.txt", "a {\r\n  b\r\n}\r\n")
    wr.window?.orderBack(nil)
    click(wr, line: 1)
    key(wr, 36, cr)
    check(contents(vr) == "a {\r\n  b\r\n  \r\n}\r\n", "Return de verdade com CRLF: quebra CRLF e indentação repetida")
    vr.undo(nil)
    check(contents(vr) == "a {\r\n  b\r\n}\r\n", "⌘Z: original")
    wr.window?.close()
}

// ───── 1c. Chaves, pelo caminho real da janela (validação manual da D4) ─────
do {
    // O caso relatado: Enter no fim de "    if a > 0 {" → dois níveis (8 espaços).
    let (wc, vp) = open("chaves.rs", "fn algo() {\n    if a > 0 {\n    }\n}\n")
    wc.window?.orderBack(nil)
    click(wc, line: 1)
    key(wc, 36, cr)
    let afterEnter = "fn algo() {\n    if a > 0 {\n        \n    }\n}\n"
    check(contents(vp) == afterEnter && vp.document!.selection == .caret(byte(vp, "{\n        \n") + 10),
          "Enter no fim de \"    if a > 0 {\": nova linha com dois níveis (8 espaços), cursor depois deles")
    key(wc, 7, "x")
    check(contents(vp).contains("if a > 0 {\n        x\n    }"), "o que se digita entra dentro do bloco")
    vp.undo(nil); vp.undo(nil)
    check(contents(vp) == "fn algo() {\n    if a > 0 {\n    }\n}\n", "⌘Z: um desfazer para o x e um para o Enter")
    // Enter no fim de uma linha seguida de uma que começa com "}": repete (sem nível a mais).
    click(wc, line: 0)
    key(wc, 36, cr)
    check(contents(vp).hasPrefix("fn algo() {\n    \n    if a > 0 {"), "Enter depois de \"fn algo() {\": um nível (4 espaços)")
    vp.undo(nil)
    wc.window?.close()

    // Entre {} na mesma linha.
    let (wb, vb) = open("entre.rs", "fn a() {\n    if x {}\n}\n")
    wb.window?.orderBack(nil)
    let braces = byte(vb, "{}") + 1
    click(wb, line: 1, column: braces - vb.document!.lineStartByte(1))
    check(vb.document!.selection == .caret(braces), "clique entre { e }")
    key(wb, 36, cr)
    check(contents(vb) == "fn a() {\n    if x {\n        \n    }\n}\n" && vb.document!.selection == .caret(byte(vb, "{\n        \n") + 10),
          "Enter entre {}: o } desce para a linha de baixo no nível do if, e o cursor fica na linha do meio, um nível dentro")
    vb.undo(nil)
    check(contents(vb) == "fn a() {\n    if x {}\n}\n", "⌘Z: um desfazer")
    wb.window?.close()

    // Antes de "}" com texto antes, na mesma linha.
    let (wd, vd) = open("antes.rs", "fn a() {\n    x();}\n")
    wd.window?.orderBack(nil)
    click(wd, line: 1, column: "    x();".utf8.count)
    key(wd, 36, cr)
    check(contents(vd) == "fn a() {\n    x();\n}\n", "Enter antes de } com texto antes: o } desce um nível para fora")
    wd.window?.close()

    // Tabs: Enter depois de "{" e fechar o bloco digitando "}".
    let (wt, vt) = open("chaves.c", "int a() {\n\tif (x) {\n}\n")
    wt.window?.orderBack(nil)
    click(wt, line: 1)
    key(wt, 36, cr)
    check(contents(vt) == "int a() {\n\tif (x) {\n\t\t\n}\n", "tabs: Enter depois de { dá dois tabs")
    key(wt, 7, "y")
    key(wt, 36, cr)
    check(contents(vt) == "int a() {\n\tif (x) {\n\t\ty\n\t\t\n}\n", "Enter numa linha comum: repete os dois tabs")
    key(wt, 30, "}")
    check(contents(vt) == "int a() {\n\tif (x) {\n\t\ty\n\t}\n}\n", "digitar } numa linha só com indentação: volta um nível (fecha o bloco)")
    vt.undo(nil)
    check(contents(vt) == "int a() {\n\tif (x) {\n\t\ty\n\t\t\n}\n", "⌘Z desfaz o fechamento numa unidade")
    wt.window?.close()

    // Espaços: fechar o bloco depois de Enter; } com texto antes não mexe na indentação.
    let (ws, vs) = open("fecha.rs", "fn a() {\n    if x {\n")
    ws.window?.orderBack(nil)
    click(ws, line: 1)
    key(ws, 36, cr)
    key(ws, 7, "y"); key(ws, 36, cr)
    key(ws, 30, "}")
    check(contents(vs) == "fn a() {\n    if x {\n        y\n    }\n", "espaços: } volta 4 espaços e fecha o if")
    key(ws, 36, cr)
    key(ws, 30, "}")
    check(contents(vs) == "fn a() {\n    if x {\n        y\n    }\n}\n", "Enter e } de novo: fecha a função na coluna 1")
    key(ws, 7, "x"); key(ws, 30, "}")
    check(contents(vs).hasSuffix("}x}\n"), "} depois de texto: digitação normal")
    ws.window?.close()
}

// ───── 2. Tab e ⇧Tab em bloco, no estilo detectado ─────
let fourSpaces = "fn a() {\n    um();\n    if x {\n        dois();\n    }\n\n    três();\n}\n"
do {
    let (wc, vp) = open("quatro.rs", fourSpaces)
    let doc = vp.document!
    check(doc.detectIndentation() == IndentStyle(useTabs: false, width: 4), "detecção: 4 espaços")
    let a = byte(vp, "um") + 1, b = byte(vp, "três") + 2
    vp.applySelection(TextSelection(anchor: a, head: b))
    vp.insertTab(nil)
    let indented = "fn a() {\n        um();\n        if x {\n            dois();\n        }\n\n        três();\n}\n"
    check(contents(vp) == indented, "Tab com várias linhas selecionadas: indenta todas em 4 espaços (a linha vazia fica vazia)")
    let s = doc.selection
    check(s.anchor == doc.lineStartByte(1) && s.head == byte(vp, "três();") + "três();".utf8.count, "a seleção passa a cobrir as linhas inteiras, na mesma direção")
    vp.insertTab(nil)
    check(contents(vp).contains("\n            um();\n"), "Tab de novo: indenta de novo (a seleção continua abrangendo as linhas)")
    vp.undo(nil)
    check(contents(vp) == indented && doc.selection.anchor == doc.lineStartByte(1), "⌘Z desfaz só o último Tab, inteiro, e volta à seleção dele")
    vp.undo(nil)
    check(contents(vp) == fourSpaces && doc.selection == TextSelection(anchor: a, head: b), "outro ⌘Z: texto original e a seleção do começo")
    vp.redo(nil)
    check(contents(vp) == indented && doc.selection.anchor == doc.lineStartByte(1), "⇧⌘Z refaz o bloco com a seleção das linhas inteiras")
    vp.insertBacktab(nil)
    check(contents(vp) == fourSpaces, "⇧Tab desindenta todas as linhas abrangidas")
    vp.undo(nil)
    check(contents(vp) == indented, "⇧Tab também é uma unidade de desfazer")
    // Seleção de trás para frente que termina no começo de uma linha: essa linha fica de fora.
    vp.undo(nil)
    vp.applySelection(TextSelection(anchor: doc.lineStartByte(3), head: doc.lineStartByte(1) + 2))
    check(doc.selectedLines == 1...2, "fim na coluna 0 não inclui a linha")
    vp.insertTab(nil)
    check(contents(vp).contains("\n        um();\n        if x {\n        dois();\n"), "só as linhas 2 e 3 indentadas")
    check(doc.selection.head < doc.selection.anchor, "seleção de trás para frente continua de trás para frente")
    vp.undo(nil)
    // Navegação e edição depois do bloco.
    vp.applySelection(TextSelection(anchor: doc.lineStartByte(1), head: doc.lineStartByte(2) + 3))
    vp.insertTab(nil)
    vp.moveDownAndModifySelection(nil)
    check(doc.selectedLines == 1...3, "⇧↓ depois do bloco estende a seleção normalmente")
    vp.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(contents(vp).contains("fn a() {\nZ"), "digitar depois substitui a seleção, como sempre")
    vp.undo(nil); vp.undo(nil)
    check(contents(vp) == fourSpaces, "dois ⌘Z: original")
    wc.window?.close()
}

do {
    let (wc, vp) = open("tabs.c", "int a() {\n\tif (x) {\n\t\ty();\n\t}\n}\n")
    check(vp.document!.detectIndentation().useTabs, "detecção: tabs")
    vp.applySelection(TextSelection(anchor: 0, head: byte(vp, "}\n}") + 1))
    vp.insertTab(nil)
    check(contents(vp) == "\tint a() {\n\t\tif (x) {\n\t\t\ty();\n\t\t}\n}\n", "arquivo com tabs: Tab indenta com um tab")
    vp.insertBacktab(nil); vp.insertBacktab(nil)
    check(contents(vp) == "int a() {\nif (x) {\n\ty();\n}\n}\n", "⇧Tab duas vezes: tira um tab por vez, sem passar do início")
    wc.window?.close()
    let (wc2, vp2) = open("dois.py", "def a():\n  if x:\n    y()\n  return 1\n")
    check(vp2.document!.detectIndentation() == IndentStyle(useTabs: false, width: 2), "detecção: 2 espaços")
    vp2.applySelection(TextSelection(anchor: byte(vp2, "if"), head: byte(vp2, "y()")))
    vp2.insertTab(nil)
    check(contents(vp2) == "def a():\n    if x:\n      y()\n  return 1\n", "arquivo com 2 espaços: Tab indenta 2 espaços")
    wc2.window?.close()
    let (wc3, vp3) = open("misto.rs", "fn a() {\n    um();\n    dois();\n\ttrês();\n    if x {\n        quatro();\n    }\n}\n")
    check(vp3.document!.detectIndentation() == IndentStyle(useTabs: false, width: 4), "detecção: misto, maioria de 4 espaços")
    wc3.window?.close()
}

// ───── 3. O que não muda (E3): Tab sem seleção ou numa só linha ─────
do {
    let (wc, vp) = open("e3.txt", "abc def\nxyz\n")
    vp.applySelection(.caret(3))
    vp.insertTab(nil)
    check(contents(vp) == "abc\t def\nxyz\n", "Tab sem seleção: insere um tab (E3)")
    vp.applySelection(TextSelection(anchor: 0, head: 3))
    vp.insertTab(nil)
    check(contents(vp) == "\t\t def\nxyz\n", "Tab com seleção numa só linha: substitui a seleção (E3)")
    vp.applySelection(.caret(byte(vp, "xyz") + 1))
    vp.insertBacktab(nil)
    check(contents(vp) == "\t\t def\nxyz\n" && !(vp.document!.selection.isEmpty == false), "⇧Tab numa linha sem indentação: nada muda")
    vp.applySelection(.caret(4))
    vp.insertBacktab(nil)
    check(contents(vp) == "\t def\nxyz\n", "⇧Tab com o cursor: desindenta a linha do cursor")
    wc.window?.close()
}

// ───── 4. ⌘L ─────
do {
    let text = (1...500).map { "linha \($0)" }.joined(separator: "\n") + "\n"
    let (wc, vp) = open("linhas.txt", text)
    let editMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Editar" }?.submenu
    let item = editMenu?.items.first { $0.title == "Ir para a linha…" }
    check(item?.keyEquivalent == "l" && item?.keyEquivalentModifierMask == [.command], "menu Editar > Ir para a linha… com ⌘L")
    wc.goToLine(nil)
    pump()
    let field = wc.lastAlert?.accessoryView as? NSTextField
    check(wc.window?.attachedSheet != nil && field != nil, "⌘L abre um pedido do número da linha")
    field?.stringValue = "321"
    wc.window?.endSheet(wc.window!.attachedSheet!, returnCode: .alertFirstButtonReturn)
    pump()
    let doc = vp.document!
    let lineTop = CGFloat(320) * vp.lineHeight
    let clip = wc.textView.contentView.bounds
    check(doc.selection == .caret(doc.lineStartByte(320)) && lineTop >= clip.minY && lineTop + vp.lineHeight <= clip.maxY, "vai à linha 321 e a mostra na tela")
    wc.goTo(line: 99_999)
    check(doc.selection == .caret(doc.lineStartByte(doc.lineCount - 1)), "linha além do fim: vai à última")
    wc.goTo(line: 0)
    check(doc.selection == .caret(0) && wc.textView.contentView.bounds.minY == 0, "linha 0 ou negativa: vai à primeira")
    wc.window?.close()
}

// ───── 5. Linha, coluna e seleção na barra de estado, por caractere ─────
@MainActor
func position(_ wc: DocumentWindowController) -> String {
    pump(0.1)
    return wc.positionLabel.stringValue
}
do {
    let (wc, vp) = open("posicao.txt", "primeira\nação e\u{301} 🙂 👨‍👩‍👧 日本\r\nfim")
    vp.applySelection(.caret(byte(vp, "日本")))
    check(position(wc) == "Linha 2, coluna 12", "coluna por caractere: acentos, combinante, emoji e família contam 1 cada (\(wc.positionLabel.stringValue))")
    vp.applySelection(TextSelection(anchor: byte(vp, "ação"), head: byte(vp, "日本") + "日本".utf8.count))
    check(position(wc) == "Linha 2, coluna 14 · 13 caracteres selecionados", "tamanho da seleção por caractere (\(wc.positionLabel.stringValue))")
    vp.applySelection(TextSelection(anchor: 0, head: 1))
    check(position(wc) == "Linha 1, coluna 2 · 1 caractere selecionado", "singular")
    vp.applySelection(.caret(byte(vp, "fim") + 3))
    check(position(wc) == "Linha 3, coluna 4", "depois de CRLF, na última linha")
    vp.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(position(wc) == "Linha 3, coluna 5", "atualiza depois de digitar")
    wc.window?.close()
    var long = "x"
    for i in 0..<100_000 { long += i % 7 == 0 ? "ç" : "a" }
    let (wcL, vpL) = open("longa.txt", "antes\n" + long + "\n")
    vpL.applySelection(.caret(vpL.document!.lineStartByte(1) + long.utf8.count))
    let t0 = CACurrentMediaTime()
    wcL.updatePosition()
    let ms = (CACurrentMediaTime() - t0) * 1000
    check(wcL.positionLabel.stringValue == "Linha 2, coluna \(long.count + 1)", String(format: "linha de 100 mil caracteres, cursor no fim: coluna exata, calculada em %.2f ms fora do caminho da tecla", ms))
    wcL.window?.close()
}

for wc in delegate.controllers { wc.window?.close() }
pump()
try? fm.removeItem(at: dir)
print("\nD4: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
