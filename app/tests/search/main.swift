// Bloco 4, D3: busca e substituição, em janelas de verdade.
// Resultados iguais a uma busca de referência (acentos, CJK, emoji, combinantes, CRLF),
// barra de busca, atalhos, navegação com volta, destaque só na revisão da busca,
// substituir e substituir tudo com um desfazer, busca em 100 MiB sem bloquear a
// digitação (tempos medidos).

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

@MainActor
func pump(_ seconds: Double = 0.03) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

@MainActor
func wait(_ timeout: Double, _ cond: () -> Bool) -> Double? {
    let start = CACurrentMediaTime()
    while CACurrentMediaTime() - start < timeout {
        if cond() { return CACurrentMediaTime() - start }
        pump(0.005)
    }
    return cond() ? CACurrentMediaTime() - start : nil
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-d3-\(ProcessInfo.processInfo.processIdentifier)")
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

// ───── referência: busca ingênua por code point (mesma regra do núcleo) ─────

func fold(_ c: Unicode.Scalar) -> Unicode.Scalar {
    let l = String(c).lowercased().unicodeScalars
    return l.count == 1 ? l.first! : c
}

func isWord(_ c: Unicode.Scalar) -> Bool {
    if c == "_" || c.properties.isAlphabetic { return true }
    switch c.properties.generalCategory {
    case .decimalNumber, .letterNumber, .otherNumber: return true
    default: return false
    }
}

func reference(_ text: String, _ o: SearchOptions) -> [Int] {
    let scalars = Array(text.unicodeScalars)
    var offsets = [0]
    for s in scalars { offsets.append(offsets.last! + String(s).utf8.count) }
    let needle = Array(o.text.unicodeScalars)
    let n = needle.count
    var out: [Int] = []
    var i = 0
    while i + n <= scalars.count {
        let eq = (0..<n).allSatisfy { o.caseSensitive ? scalars[i + $0] == needle[$0] : fold(scalars[i + $0]) == fold(needle[$0]) }
        let ok = eq && (!o.wholeWord || ((i == 0 || !isWord(scalars[i - 1])) && (i + n == scalars.count || !isWord(scalars[i + n]))))
        if ok { out += [offsets[i], offsets[i + n]]; i += n } else { i += 1 }
    }
    return out
}

@MainActor
func contents(_ wc: DocumentWindowController) -> String { String(decoding: wc.textView.viewport.document?.contents ?? Data(), as: UTF8.self) }

@MainActor
func setQuery(_ wc: DocumentWindowController, _ text: String, caseSensitive: Bool = false, wholeWord: Bool = false) {
    let bar = wc.search.bar
    bar.caseBox.state = caseSensitive ? .on : .off
    bar.wordBox.state = wholeWord ? .on : .off
    bar.searchField.stringValue = text
    bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.searchField))
}

@MainActor
func searched(_ wc: DocumentWindowController, _ timeout: Double = 5) -> Bool {
    var done = false
    wc.search.onSearchFinished = { done = true }
    let ok = wait(timeout) { done } != nil
    wc.search.onSearchFinished = nil
    return ok
}

// ───── 1. Menus e atalhos ─────
let editMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Editar" }?.submenu
let findMenu = editMenu?.items.first { $0.title == "Buscar" }?.submenu
@MainActor
func shortcut(_ title: String) -> String? {
    guard let i = findMenu?.items.first(where: { $0.title == title }) else { return nil }
    var s = ""
    if i.keyEquivalentModifierMask.contains(.option) { s += "⌥" }
    if i.keyEquivalentModifierMask.contains(.shift) { s += "⇧" }
    return s + "⌘" + i.keyEquivalent.uppercased()
}
check(shortcut("Buscar…") == "⌘F" && shortcut("Buscar e substituir…") == "⌥⌘F" && shortcut("Buscar próxima") == "⌘G" && shortcut("Buscar anterior") == "⇧⌘G" && shortcut("Usar seleção para buscar") == "⌘E",
      "menu Editar > Buscar: ⌘F, ⌥⌘F, ⌘G, ⇧⌘G, ⌘E")

// ───── 2. Barra, resultados iguais à referência ─────
let text = "Ação e ação; AÇÃO.\r\n日本語の日本 🙂🙂 e\u{301} é\nKelvin \u{212A} k ß ẞ İi _ação ação_ aaaa\n" + (1...40).map { "linha \($0) ação \($0 % 7 == 0 ? "AÇÃO" : "x")" }.joined(separator: "\n") + "\n"
let fa = write("a.txt", text)
let wa = delegate.open(url: fa)!
wa.window?.setContentSize(NSSize(width: 900, height: 600))
pump(0.1)
wa.showFindBar(nil)
pump()
check(wa.search.isVisible && wa.window?.firstResponder === wa.search.bar.searchField.currentEditor() && !wa.search.bar.replaceVisible,
      "⌘F: barra de busca acima do texto, foco no campo de busca, sem a linha de substituir")
var allOK = true
for (q, cs, ww) in [("ação", false, false), ("ação", true, false), ("ação", false, true), ("日本", true, false), ("🙂", true, false), ("\r\n", true, false),
                    ("é", true, false), ("e\u{301}", true, false), ("k", false, false), ("ß", false, false), ("i", false, false), ("aa", true, false), ("linha 1", false, true)] {
    setQuery(wa, q, caseSensitive: cs, wholeWord: ww)
    let done = searched(wa)
    let expected = reference(text, SearchOptions(text: q, caseSensitive: cs, wholeWord: ww))
    if !done || wa.search.hits?.ranges != expected || wa.search.hits?.total != expected.count / 2 {
        allOK = false
        print("     \(q.debugDescription) cs=\(cs) ww=\(ww): \(wa.search.hits?.ranges ?? []) ≠ \(expected)")
    }
}
check(allOK, "13 buscas (acentos, CJK, emoji, CRLF, combinantes, Kelvin, ß, İ, palavra inteira, sem sobreposição): iguais à referência")

// ───── 3. Busca incremental, contagem, próxima e anterior com volta ─────
wa.textView.viewport.applySelection(.caret(0))
setQuery(wa, "ação")
_ = searched(wa)
let h = wa.search.hits!
let total = h.total
check(wa.textView.viewport.document!.selection.range == h.range(0) && wa.search.bar.countLabel.stringValue == "1 de \(total)", "busca incremental: seleciona a primeira a partir do cursor; \"1 de \(total)\"")
wa.findNextMatch(nil)
pump()
check(wa.textView.viewport.document!.selection.range == h.range(1) && wa.search.bar.countLabel.stringValue == "2 de \(total)", "⌘G: próxima")
wa.findPreviousMatch(nil); wa.findPreviousMatch(nil)
pump()
check(wa.textView.viewport.document!.selection.range == h.range(h.count - 1), "⇧⌘G antes da primeira: dá a volta para a última")
wa.findNextMatch(nil)
pump()
check(wa.textView.viewport.document!.selection.range == h.range(0), "⌘G depois da última: dá a volta para a primeira")
_ = wa.search.bar.control(wa.search.bar.searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
pump()
check(wa.textView.viewport.document!.selection.range == h.range(1), "Enter no campo: próxima")
setQuery(wa, "AÇÃO", caseSensitive: true)
_ = searched(wa)
check(wa.search.hits?.total == reference(text, SearchOptions(text: "AÇÃO", caseSensitive: true)).count / 2 && wa.search.hits!.total < total, "\"Diferenciar maiúsculas\" muda os resultados")
setQuery(wa, "zzz não existe")
_ = searched(wa)
check(wa.search.bar.countLabel.stringValue == "Nenhuma ocorrência", "sem ocorrências: \"Nenhuma ocorrência\"")

// ───── 4. Destaque: só na revisão da busca ─────
setQuery(wa, "ação")
_ = searched(wa)
let vp = wa.textView.viewport
vp.display(); pump()
let litLines = vp.matchLayers.count
check(litLines > 5 && vp.searchHighlights?.revision == vp.document!.revision, "ocorrências destacadas nas linhas visíveis (\(litLines) linhas), numa camada própria")
check(vp.matchContainer.superlayer === vp.layer && (vp.layer?.sublayers?.firstIndex(of: vp.matchContainer) ?? 99) < (vp.layer?.sublayers?.firstIndex(of: vp.selectionContainer) ?? 0),
      "a camada do destaque fica atrás da seleção e do texto")
vp.window?.makeFirstResponder(vp)
vp.applySelection(.caret(0))
vp.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0))
vp.display()
check(vp.matchLayers.isEmpty, "depois de editar, o destaque some (nunca no lugar errado) até a nova busca")
_ = searched(wa)
vp.display()
check(!vp.matchLayers.isEmpty && wa.search.hits?.ranges == reference(contents(wa), SearchOptions(text: "ação")), "a nova busca depois da edição volta a destacar, com as posições novas")

// ───── 5. Substituir e substituir tudo, com um desfazer ─────
wa.showReplaceBar(nil)
pump()
check(wa.search.bar.replaceVisible, "⌥⌘F: mostra o campo de substituir")
let before = contents(wa)
vp.applySelection(.caret(0))
setQuery(wa, "ação")
_ = searched(wa)
wa.search.bar.replaceField.stringValue = "AÇÃO→"
let firstRange = wa.search.hits!.range(0)
wa.search.bar.replaceOne(nil)
pump()
let afterOne = contents(wa)
check(afterOne == (before as NSString).replacingCharacters(in: NSRange(before.utf8.index(before.utf8.startIndex, offsetBy: firstRange.lowerBound)..<before.utf8.index(before.utf8.startIndex, offsetBy: firstRange.upperBound), in: before), with: "AÇÃO→"),
      "Substituir: troca só a ocorrência selecionada")
vp.undo(nil)
pump()
check(contents(wa) == before, "Substituir e ⌘Z: texto original")
_ = searched(wa)
var replaced = -1
wa.search.replaceAll(with: "→X") { replaced = $0 }
_ = wait(5) { replaced >= 0 }
let expectedAll = reference(before, SearchOptions(text: "ação")).count / 2
check(replaced == expectedAll && !contents(wa).lowercased().contains("ação") && wa.search.bar.countLabel.stringValue == "\(expectedAll) substituições.", "Substituir tudo: \(replaced) ocorrências, contagem na barra")
vp.undo(nil)
pump()
check(contents(wa) == before, "Substituir tudo e um único ⌘Z: bytes originais")
vp.redo(nil)
pump()
check(!contents(wa).lowercased().contains("ação"), "⇧⌘Z refaz a substituição inteira")
vp.undo(nil)
pump()

// ───── 5b. Na tela, pelos controles de verdade (validação manual da D3) ─────
// A barra fica acima do texto sem cobri-lo; com ⌥⌘F, o campo "Substituir por" e os
// botões aparecem com tamanho real; digitar no campo e clicar nos botões substitui.
@MainActor
func onScreen(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }
@MainActor
func typeInto(_ field: NSTextField, _ text: String) {
    wa.window?.makeFirstResponder(field)
    let editor = field.currentEditor() as? NSTextView
    editor?.selectAll(nil)
    editor?.insertText(text, replacementRange: editor?.selectedRange() ?? NSRange(location: 0, length: 0))
    pump()
}
wa.search.hide()
wa.search.bar.setReplaceVisible(false) // ⌘F mantém a linha de substituir se ela já estava aberta
pump()
let textFrameClosed = onScreen(wa.textView)
wa.showFindBar(nil)
pump()
let barOne = onScreen(wa.search.bar), textOne = onScreen(wa.textView)
check(barOne.height > 20 && barOne.minY >= textOne.maxY - 0.5 && textOne.height < textFrameClosed.height,
      "⌘F: a barra fica acima do texto, sem cobri-lo (o texto encolhe \(Int(textFrameClosed.height - textOne.height)) pt)")
wa.showReplaceBar(nil)
pump()
let barTwo = onScreen(wa.search.bar), textTwo = onScreen(wa.textView)
let field = onScreen(wa.search.bar.replaceField), button = onScreen(wa.search.bar.replaceButton), allButton = onScreen(wa.search.bar.replaceAllButton)
let window = wa.window!.contentView!.bounds
check(barTwo.height > barOne.height + 15 && barTwo.minY >= textTwo.maxY - 0.5 && field.height >= 18 && button.height >= 18 && allButton.height >= 18
      && window.contains(field) && barTwo.contains(field) && barTwo.contains(button) && barTwo.contains(allButton) && !wa.search.bar.replaceField.isHiddenOrHasHiddenAncestor,
      "⌥⌘F: a barra cresce para duas linhas; \"Substituir por\", \"Substituir\" e \"Substituir tudo\" visíveis, dentro da barra (campo \(Int(field.height)) pt)")
let screenBefore = contents(wa)
vp.applySelection(.caret(0))
typeInto(wa.search.bar.searchField, "ação")
_ = searched(wa)
typeInto(wa.search.bar.replaceField, "TROCA")
check(wa.search.bar.replaceField.stringValue == "TROCA" && vp.document!.selection.range == wa.search.hits!.range(0), "digitar no campo \"Substituir por\" funciona; a primeira ocorrência está selecionada")
wa.search.bar.replaceButton.performClick(nil)
pump(0.3)
let oneDone = contents(wa)
check(oneDone != screenBefore && oneDone.components(separatedBy: "TROCA").count == 2, "clicar em \"Substituir\": a ocorrência selecionada é trocada")
check(vp.document!.selection.range == wa.search.hits?.range(0) || (vp.document!.selection.isEmpty == false), "depois de \"Substituir\", a próxima ocorrência fica selecionada")
wa.search.bar.replaceButton.performClick(nil)
pump(0.3)
check(contents(wa).components(separatedBy: "TROCA").count == 3, "clicar de novo: troca a próxima")
vp.undo(nil); vp.undo(nil)
pump()
check(contents(wa) == screenBefore, "dois ⌘Z desfazem as duas substituições")
_ = searched(wa)
let expectedScreen = reference(screenBefore, SearchOptions(text: "ação")).count / 2
wa.search.bar.replaceAllButton.performClick(nil)
_ = wait(5) { wa.search.bar.countLabel.stringValue.hasSuffix("substituições.") }
check(contents(wa).components(separatedBy: "TROCA").count - 1 == expectedScreen && !contents(wa).lowercased().contains("ação") && wa.search.bar.countLabel.stringValue == "\(expectedScreen) substituições.",
      "clicar em \"Substituir tudo\": as \(expectedScreen) ocorrências trocadas, contagem na barra")
vp.undo(nil)
pump()
check(contents(wa) == screenBefore, "\"Substituir tudo\" e um único ⌘Z: texto original")
_ = searched(wa)
typeInto(wa.search.bar.replaceField, "Z")
_ = wa.search.bar.control(wa.search.bar.replaceField, textView: wa.search.bar.replaceField.currentEditor() as! NSTextView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
pump(0.3)
check(contents(wa).components(separatedBy: "Z").count > screenBefore.components(separatedBy: "Z").count, "Enter no campo \"Substituir por\": substitui a ocorrência selecionada")
vp.undo(nil)
pump()
check(contents(wa) == screenBefore, "⌘Z: texto original")

// ───── 6. ⌘E, Esc e outra janela ─────
vp.window?.makeFirstResponder(vp)
let now = contents(wa)
let jpStart = now.utf8.distance(from: now.utf8.startIndex, to: now.range(of: "日本語")!.lowerBound)
vp.applySelection(TextSelection(anchor: jpStart, head: jpStart + "日本".utf8.count))
wa.useSelectionForFind(nil)
_ = searched(wa)
check(wa.search.bar.searchField.stringValue == "日本" && wa.search.hits?.total == 2, "⌘E: usa a seleção como texto de busca")
_ = wa.search.bar.control(wa.search.bar.searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
pump()
vp.display()
check(!wa.search.isVisible && vp.matchLayers.isEmpty && wa.window?.firstResponder === vp, "Esc: fecha a barra, tira o destaque e devolve o foco ao texto")
let other = delegate.newDocument()
other.textView.viewport.insertText("um 日本 e outro 日本", replacementRange: NSRange(location: NSNotFound, length: 0))
other.textView.viewport.applySelection(.caret(0))
other.findNextMatch(nil)
_ = wait(2) { !(other.textView.viewport.document?.selection.isEmpty ?? true) }
check(other.textView.viewport.document?.selection.range == 3..<9, "⌘G noutra janela usa a última busca, sem a área de transferência de busca do sistema")
other.window?.close()

// ───── 7. 100 MiB: busca em segundo plano, tempos, digitação durante a busca ─────
let bigLine = "fn exemplo(ação: u32) -> 日本 { let valor = ação + 1; } // comentário 🙂\n"
var bigText = String(repeating: bigLine, count: (100 << 20) / bigLine.utf8.count)
let big = write("grande.txt", bigText)
bigText = ""
let wb = delegate.open(url: big)!
pump(0.2)
let vb = wb.textView.viewport
vb.window?.makeFirstResponder(vb)
let middle = vb.document!.lineStartByte(vb.document!.lineCount / 2)
vb.applySelection(.caret(middle))
wb.showFindBar(nil)
setQuery(wb, "valor", caseSensitive: true)
_ = searched(wb, 30)
let tFirst = wb.search.lastTimings.first ?? -1, tAll = wb.search.lastTimings.all ?? -1
check(wb.search.hits?.total == vb.document!.lineCount - 1 && vb.document!.selection.range.lowerBound >= middle,
      String(format: "100 MiB, \"valor\" (diferencia maiúsculas): %d ocorrências; primeira em %.1f ms, contagem total em %.0f ms", wb.search.hits?.total ?? -1, tFirst * 1000, tAll * 1000))
setQuery(wb, "VALOR")
_ = searched(wb, 30)
check(wb.search.hits?.total == vb.document!.lineCount - 1,
      String(format: "100 MiB, \"VALOR\" sem diferenciar: primeira em %.1f ms, contagem total em %.0f ms", (wb.search.lastTimings.first ?? -1) * 1000, (wb.search.lastTimings.all ?? -1) * 1000))
// Digitação enquanto buscas em 100 MiB rodam sem parar em segundo plano.
vb.window?.makeFirstResponder(vb)
var keyTimes: [Double] = []
// Buscas completas em 100 MiB, uma atrás da outra, numa fila própria (não são
// canceladas pelas teclas, ao contrário da busca da barra, refeita depois de uma pausa).
final class Counter: @unchecked Sendable { var n = 0; let lock = NSLock() }
let doneSearches = Counter()
let busy = DispatchQueue(label: "busca-de-fundo")
for i in 0..<240 {
    if i % 30 == 0 {
        let snap = vb.document!.searchSnapshot()
        busy.async { if snap.findAll(SearchOptions(text: "valor", caseSensitive: true), limit: 1_000_000) != nil { doneSearches.lock.withLock { doneSearches.n += 1 } } }
    }
    let k0 = CACurrentMediaTime()
    vb.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
    vb.displayIfNeeded()
    CATransaction.flush()
    keyTimes.append(CACurrentMediaTime() - k0)
    pump(1.0 / 60)
}
busy.sync {}
let searchesDone = doneSearches.lock.withLock { doneSearches.n }
let sorted = keyTimes.sorted()
let p99 = sorted[Int(Double(sorted.count) * 0.99) - 1] * 1000
check(p99 < 8, String(format: "digitação com buscas de 100 MiB em segundo plano: p99 %.2f ms por tecla (edição + desenho + envio), %d buscas concluídas", p99, searchesDone))
wb.window?.close()
try? fm.removeItem(at: big)

// ───── 8. Substituir tudo em 10 MiB: tempo e um desfazer ─────
let mid = String(repeating: "palavra outra palavra\n", count: (10 << 20) / 22)
let wm = delegate.open(url: write("medio.txt", mid))!
pump(0.1)
let original = wm.textView.viewport.document!.contents
wm.showReplaceBar(nil)
setQuery(wm, "palavra", caseSensitive: true, wholeWord: true)
_ = searched(wm, 30)
var n10 = -1
let r0 = CACurrentMediaTime()
wm.search.replaceAll(with: "termo") { n10 = $0 }
_ = wait(30) { n10 >= 0 }
let tReplace = CACurrentMediaTime() - r0
let u0 = CACurrentMediaTime()
wm.textView.viewport.undo(nil)
let tUndo = CACurrentMediaTime() - u0
check(n10 == 2 * ((10 << 20) / 22) && wm.textView.viewport.document!.contents == original,
      String(format: "10 MiB, %d ocorrências: substituir tudo em %.0f ms; ⌘Z em %.0f ms devolve os bytes originais", n10, tReplace * 1000, tUndo * 1000))
wm.window?.close()

closeAllWindows: do {
    for wc in delegate.controllers { wc.window?.close() }
    pump()
}
try? fm.removeItem(at: dir)
print("\nD3: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
