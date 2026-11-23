// E7 (bloco 3, R6): bateria de acessibilidade, sucessora da validação da PoC-1.
//
// Consulta a janela real pela API de acessibilidade do sistema (AXUIElement), como o
// VoiceOver faz, passando pelo despacho de acessibilidade do AppKit (para o próprio
// processo, sem a comunicação entre processos; os tempos não a incluem). Navegação
// e seleção por teclas (NSEvent pela janela); notificações por AXObserver.
// Testes: AX (atributos e consultas), NAV (navegação), SEL (seleção), LL (linha de 100
// mil caracteres), BIG (100 MiB) e IME (texto marcado fora da acessibilidade).

import AppKit
import ApplicationServices
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ id: String, _ what: String) {
    if ok { passes += 1; print("ok    \(id) \(what)") } else { failures += 1; print("FALHA \(id) \(what)") }
}

guard AXIsProcessTrusted() else {
    print("FALHA a bateria precisa da permissão de acessibilidade para este processo (Ajustes do Sistema > Privacidade e Segurança > Acessibilidade)")
    exit(1)
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-e7-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }

func write(_ name: String, _ bytes: [UInt8]) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data(bytes).write(to: url)
    return url
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.finishLaunching() // registra o app no servidor de acessibilidade
app.activate(ignoringOtherApps: true)

@MainActor
func pump(_ seconds: Double = 0.02) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

// MARK: Cliente de acessibilidade (outra thread)

final class Box<T>: @unchecked Sendable {
    var value: T?
    var done = false
    let lock = NSLock()
}

/// Executa uma consulta pela API de acessibilidade. Para o próprio processo, o AppKit a
/// atende na thread de quem chama (sem comunicação entre processos): por isso a consulta
/// é feita na thread principal, onde o VoiceOver (outro processo) também é atendido.
@MainActor
func ax<T>(_ body: () -> T) -> T { body() }

nonisolated(unsafe) let appElement = AXUIElementCreateApplication(getpid())

@Sendable func copyAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}

@Sendable func copyParam(_ el: AXUIElement, _ name: String, _ p: AnyObject) -> AnyObject? {
    var v: CFTypeRef?
    return AXUIElementCopyParameterizedAttributeValue(el, name as CFString, p, &v) == .success ? v : nil
}

func axRange(_ r: NSRange) -> AXValue {
    var c = CFRange(location: r.location, length: r.length)
    return AXValueCreate(.cfRange, &c)!
}

func nsRange(_ v: AnyObject?) -> NSRange? {
    guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var c = CFRange()
    return AXValueGetValue(v as! AXValue, .cfRange, &c) ? NSRange(location: c.location, length: c.length) : nil
}

func cgRect(_ v: AnyObject?) -> CGRect? {
    guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var r = CGRect.zero
    return AXValueGetValue(v as! AXValue, .cgRect, &r) ? r : nil
}

/// Elemento focado do app (o editor).
@MainActor
func focused() -> AXUIElement? {
    ax { copyAttr(appElement, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement } }
}

@MainActor func attr(_ el: AXUIElement, _ name: String) -> AnyObject? { nonisolated(unsafe) let e = el; return ax { copyAttr(e, name) } }
@MainActor func param(_ el: AXUIElement, _ name: String, _ p: AnyObject) -> AnyObject? {
    nonisolated(unsafe) let e = el, q = p
    return ax { copyParam(e, name, q) }
}
@MainActor func setAttr(_ el: AXUIElement, _ name: String, _ v: AnyObject) -> AXError {
    nonisolated(unsafe) let e = el, w = v
    return ax { AXUIElementSetAttributeValue(e, name as CFString, w) }
}
@MainActor func timed<T>(_ f: () -> T) -> (T, Double) {
    let t = CACurrentMediaTime(); let v = f(); return (v, (CACurrentMediaTime() - t) * 1000)
}

// MARK: Notificações (AXObserver)

nonisolated(unsafe) var notes: [(String, [String: Any])] = []
let observerCallback: AXObserverCallbackWithInfo = { _, _, name, info, _ in
    notes.append((name as String, (info as? [String: Any]) ?? [:]))
}
nonisolated(unsafe) var observer: AXObserver?

@MainActor
func observe(_ el: AXUIElement) {
    if observer == nil {
        var o: AXObserver?
        AXObserverCreateWithInfoCallback(getpid(), observerCallback, &o)
        observer = o
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o!), .defaultMode)
    }
    for n in [kAXValueChangedNotification, kAXSelectedTextChangedNotification] {
        AXObserverAddNotification(observer!, el, n as CFString, nil)
    }
}

/// Notificações recebidas durante `action` (espera chegarem).
@MainActor
func notifications(_ action: () -> Void) -> [(String, [String: Any])] {
    pump(0.05)
    notes.removeAll()
    action()
    let deadline = Date().addingTimeInterval(1)
    while Date() < deadline { pump(0.02); if !notes.isEmpty { pump(0.05); break } }
    return notes
}

// MARK: Teclas

@MainActor
func key(_ window: NSWindow, _ keyCode: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                 isARepeat: false, keyCode: keyCode)!
        window.sendEvent(e)
    }
    pump(0.005)
}
let arrow: NSEvent.ModifierFlags = [.function, .numericPad]
func fk(_ c: Int) -> String { String(Character(UnicodeScalar(c)!)) }
@MainActor func left(_ w: NSWindow, _ m: NSEvent.ModifierFlags = []) { key(w, 123, fk(NSLeftArrowFunctionKey), arrow.union(m)) }
@MainActor func right(_ w: NSWindow, _ m: NSEvent.ModifierFlags = []) { key(w, 124, fk(NSRightArrowFunctionKey), arrow.union(m)) }
@MainActor func down(_ w: NSWindow) { key(w, 125, fk(NSDownArrowFunctionKey), arrow) }
@MainActor func up(_ w: NSWindow) { key(w, 126, fk(NSUpArrowFunctionKey), arrow) }

// MARK: Documentos

@MainActor
func openController(_ url: URL) -> (DocumentWindowController, TextViewport, EditorDocument, AXUIElement) {
    let wc = DocumentWindowController()
    wc.open(url: url)
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    app.activate(ignoringOtherApps: true)
    pump(0.2)
    var el: AXUIElement?
    for _ in 0..<50 { el = focused(); if el != nil { break }; pump(0.05) }
    if el == nil {
        let codes: [String] = ax {
            [kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute, kAXRoleAttribute, kAXWindowsAttribute].map { name in
                var v: CFTypeRef?
                let e = AXUIElementCopyAttributeValue(appElement, name as CFString, &v)
                return "\(name)=\(e.rawValue)"
            }
        }
        print("SONDA elemento focado ausente: \(codes); ativo=\(NSApp.isActive) chave=\(wc.window?.isKeyWindow ?? false)")
        exit(1)
    }
    return (wc, vp, vp.document!, el!)
}

func string(_ v: AnyObject?) -> String? { v as? String }
func int(_ v: AnyObject?) -> Int? { (v as? NSNumber)?.intValue }

let special = "    let message = \"Olá, mundo! 你好 🚀👩\u{200D}💻 🇧🇷 e\u{301} \u{1100}\u{1161}\u{11A8} \u{0915}\u{094D}\u{0937}\";"
var lines: [String] = []
var k = 0
while lines.joined(separator: "\n").utf8.count < 1 << 20 {
    lines.append(k == 10 ? special : (k == 11 ? "abcdef ghi jkl" : "    let limit = \(k * 7 % 1000); // linha \(k) com ação e 漢字"))
    k += 1
}
lines[20] = "linha com CRLF\r"
let mibText = lines.joined(separator: "\n") + "\n"

// ═════ AX: atributos e consultas ═════
let (wc, vp, doc, el) = openController(write("1mib.txt", Array(mibText.utf8)))
let w = wc.window!
observe(el)
check(string(attr(el, kAXRoleAttribute)) == "AXTextArea" && string(attr(el, kAXRoleDescriptionAttribute))?.isEmpty == false, "AX-01",
      "o editor é o elemento focado, papel de área de texto (\(string(attr(el, kAXRoleDescriptionAttribute)) ?? "-"))")
check(string(attr(el, kAXDescriptionAttribute))?.isEmpty == false, "AX-02", "rótulo para o VoiceOver: \(string(attr(el, kAXDescriptionAttribute)) ?? "-")")
check(int(attr(el, kAXNumberOfCharactersAttribute)) == mibText.utf16.count, "AX-03", "número de caracteres = \(int(attr(el, kAXNumberOfCharactersAttribute)) ?? -1) (UTF-16 do documento)")
let line10 = mibText.utf16.distance(from: mibText.startIndex, to: mibText.range(of: special)!.lowerBound)
let a04 = NSRange(location: line10 + 4, length: 0)
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(a04)); pump()
check(nsRange(attr(el, kAXSelectedTextRangeAttribute)) == a04 && int(attr(el, kAXInsertionPointLineNumberAttribute)) == 10
      && doc.selection == .caret(doc.byte(ofUTF16: line10 + 4)), "AX-04", "posicionar o cursor por acessibilidade: \(nsRange(attr(el, kAXSelectedTextRangeAttribute)).map { "\($0)" } ?? "-"), linha \(int(attr(el, kAXInsertionPointLineNumberAttribute)) ?? -1)")
let typed = notifications { key(w, 7, "x") }
let valueNote = typed.first { $0.0 == kAXValueChangedNotification }
let change = (valueNote?.1["AXTextChangeValues"] as? [[String: Any]])?.first
check(valueNote != nil && (change?["AXTextEditType"] as? Int) == 3 && (change?["AXTextChangeValue"] as? String) == "x", "AX-05",
      "AXValueChanged ao digitar, com edição do tipo digitação e o texto (\(typed.map(\.0)))")
let moved = notifications { right(w) }
let sel = moved.first { $0.0 == kAXSelectedTextChangedNotification }?.1
check((sel?["AXTextSelectionGranularity"] as? Int) == 1 && (sel?["AXTextSelectionDirection"] as? Int) == 4 && (sel?["AXTextStateChangeType"] as? Int) == 2, "AX-06",
      "AXSelectedTextChanged ao mover, com granularidade caractere e direção seguinte")
left(w)
key(w, 51, fk(NSBackspaceCharacter)) // volta para depois do x e o apaga
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: line10 + 4, length: 0))); pump()
check(text(of: doc) == mibText, "AX-05b", "documento de volta ao original depois do teste de digitação")
func text(of d: EditorDocument) -> String { String(decoding: d.contents, as: UTF8.self) }
let range11 = nsRange(param(el, kAXRangeForLineParameterizedAttribute, 11 as NSNumber))
check(range11.flatMap { string(param(el, kAXStringForRangeParameterizedAttribute, axRange($0))) } == "abcdef ghi jkl\n", "AX-07",
      "texto da linha (AXStringForRange(AXRangeForLine(11))), com o terminador")
check(string(param(el, kAXStringForRangeParameterizedAttribute, axRange(nsRange(param(el, kAXRangeForLineParameterizedAttribute, 10 as NSNumber))!))) == special + "\n",
      "AX-07b", "linha com emoji, ZWJ, bandeira, combinante, hangul e devanágari exata")
let crlf = nsRange(param(el, kAXRangeForLineParameterizedAttribute, 20 as NSNumber))
check(crlf.flatMap { string(param(el, kAXStringForRangeParameterizedAttribute, axRange($0))) } == "linha com CRLF\r\n", "AX-07c", "linha com CRLF: o terminador inteiro na linha")
let visible = nsRange(attr(el, kAXVisibleCharacterRangeAttribute))
check(visible != nil && string(attr(el, kAXValueAttribute)) == visible.flatMap { string(param(el, kAXStringForRangeParameterizedAttribute, axRange($0))) }, "AX-08",
      "AXValue = texto visível (\(visible?.length ?? -1) caracteres; o documento inteiro não é montado)")
// Caracteres compostos: o intervalo de cada um pelo índice.
let base10 = line10
func idx(_ s: String) -> Int { base10 + special.utf16.distance(from: special.startIndex, to: special.range(of: s)!.lowerBound) }
let clusters: [(String, Int)] = [("🚀", 2), ("👩\u{200D}💻", 5), ("🇧🇷", 4), ("e\u{301}", 2), ("\u{1100}\u{1161}\u{11A8}", 3), ("\u{0915}\u{094D}\u{0937}", 3), ("你", 1)]
var clusterOK = true
var clusterInfo: [String] = []
for (s, len) in clusters {
    let i = idx(s)
    for inner in 0..<len {
        let r = nsRange(param(el, kAXRangeForIndexParameterizedAttribute, (i + inner) as NSNumber))
        if r != NSRange(location: i, length: len) { clusterOK = false; clusterInfo.append("\(s)+\(inner): \(r.map { "\($0)" } ?? "-")") }
    }
}
check(clusterOK, "AX-09", "AXRangeForIndex devolve o caractere inteiro (emoji, ZWJ, bandeira, combinante, hangul, devanágari, CJK) \(clusterInfo)")
// Limites de um caractere: na linha, crescentes, iguais ao cursor desenhado.
let bA = cgRect(param(el, kAXBoundsForRangeParameterizedAttribute, axRange(NSRange(location: idx("Olá"), length: 1))))
let bB = cgRect(param(el, kAXBoundsForRangeParameterizedAttribute, axRange(NSRange(location: idx("Olá") + 1, length: 1))))
let caretScreen = w.convertToScreen(vp.convert(vp.caretRect(at: doc.byte(ofUTF16: idx("Olá"))), to: nil))
let axScreenHeight = NSScreen.screens.first!.frame.height // AX usa origem no canto superior esquerdo
let caretTop = axScreenHeight - caretScreen.maxY
check(bA != nil && bB != nil && bA!.width > 0 && bB!.minX >= bA!.maxX - 0.5 && abs(bA!.minX - caretScreen.minX) < 1 && abs(bA!.minY - caretTop) < 1 && abs(bA!.height - vp.lineHeight) < 0.5,
      "AX-10", "AXBoundsForRange com precisão de caractere, igual à posição do cursor (\(bA.map { "\($0)" } ?? "-"))")
let center = CGPoint(x: bB!.midX, y: bB!.midY)
var pt = center
let ptValue = AXValueCreate(.cgPoint, &pt)!
let atPoint = nsRange(param(el, kAXRangeForPositionParameterizedAttribute, ptValue))
check(atPoint == NSRange(location: idx("Olá") + 1, length: 1), "AX-11", "AXRangeForPosition no centro de um caractere devolve esse caractere")
let multi = cgRect(param(el, kAXBoundsForRangeParameterizedAttribute, axRange(NSRange(location: idx("Olá"), length: 60))))
check(multi.map { $0.height >= 2 * vp.lineHeight - 0.5 } ?? false, "AX-12", "AXBoundsForRange de várias linhas cobre todas elas")
check(nsRange(param(el, kAXStyleRangeForIndexParameterizedAttribute, 5 as NSNumber)) == NSRange(location: 0, length: mibText.utf16.count), "AX-13", "AXStyleRangeForIndex: um só estilo")
check(int(param(el, kAXLineForIndexParameterizedAttribute, crlf!.location as NSNumber)) == 20 && int(param(el, kAXLineForIndexParameterizedAttribute, (NSMaxRange(crlf!) - 1) as NSNumber)) == 20
      && int(param(el, kAXLineForIndexParameterizedAttribute, NSMaxRange(crlf!) as NSNumber)) == 21, "AX-14", "AXLineForIndex nos limites de uma linha CRLF")

// ═════ NAV: navegação por teclas ═════
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: idx("Olá"), length: 0))); pump()
down(w)
check(int(attr(el, kAXInsertionPointLineNumberAttribute)) == 11, "NAV-01", "seta para baixo: próxima linha")
up(w)
check(int(attr(el, kAXInsertionPointLineNumberAttribute)) == 10, "NAV-02", "seta para cima: linha anterior")
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: idx("🚀") + 2, length: 0))); pump()
let navNotes = notifications { left(w) }
check(nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: idx("🚀"), length: 0), "NAV-03", "seta para a esquerda atravessa o emoji inteiro")
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: idx("👩\u{200D}💻") + 5, length: 0))); pump()
left(w)
check(nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: idx("👩\u{200D}💻"), length: 0), "NAV-04", "seta para a esquerda atravessa a sequência ZWJ inteira (5 unidades)")
check((navNotes.first { $0.0 == kAXSelectedTextChangedNotification }?.1["AXTextSelectionDirection"] as? Int) == 3, "NAV-05", "notificação com direção anterior ao voltar")
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: range11!.location, length: 0))); pump()
let wordNotes = notifications { right(w, .option) }
check(nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: range11!.location + 6, length: 0)
      && (wordNotes.first { $0.0 == kAXSelectedTextChangedNotification }?.1["AXTextSelectionGranularity"] as? Int) == 2, "NAV-06", "⌥→ anda uma palavra, notificação com granularidade palavra")
let lineNotes = notifications { right(w, .command) }
check(nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: range11!.location + 14, length: 0)
      && (lineNotes.first { $0.0 == kAXSelectedTextChangedNotification }?.1["AXTextSelectionGranularity"] as? Int) == 3, "NAV-07", "⌘→ vai ao fim da linha, notificação com granularidade linha")
let downNotes = notifications { down(w) }
check((downNotes.first { $0.0 == kAXSelectedTextChangedNotification }?.1["AXTextSelectionGranularity"] as? Int) == 3, "NAV-08", "seta para baixo: notificação com granularidade linha")

// ═════ SEL: seleção ═════
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: range11!.location, length: 0))); pump()
let extendNotes = notifications { for _ in 0..<3 { right(w, .shift) } }
check(nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: range11!.location, length: 3), "SEL-01", "Shift+→ três vezes seleciona 3 caracteres")
check(string(attr(el, kAXSelectedTextAttribute)) == "abc", "SEL-02", "texto selecionado exposto: \(string(attr(el, kAXSelectedTextAttribute)) ?? "-")")
check((extendNotes.last { $0.0 == kAXSelectedTextChangedNotification }?.1["AXTextStateChangeType"] as? Int) == 3, "SEL-03", "notificação de seleção estendida")
key(w, 7, "X")
check(string(param(el, kAXStringForRangeParameterizedAttribute, axRange(nsRange(param(el, kAXRangeForLineParameterizedAttribute, 11 as NSNumber))!))) == "Xdef ghi jkl\n", "SEL-04", "digitar substitui a seleção")
vp.undo(nil); pump()
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: idx("👩\u{200D}💻") + 1, length: 2))); pump()
check(nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: idx("👩\u{200D}💻"), length: 5), "SEL-05", "seleção por acessibilidade no meio de um caractere é ajustada aos limites dele")
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: range11!.location, length: 6))); pump()
let replaced = setAttr(el, kAXSelectedTextAttribute, "ABCDEF" as NSString); pump()
check(replaced == .success && string(param(el, kAXStringForRangeParameterizedAttribute, axRange(nsRange(param(el, kAXRangeForLineParameterizedAttribute, 11 as NSNumber))!))) == "ABCDEF ghi jkl\n", "SEL-06", "AXSelectedText substitui a seleção")
vp.undo(nil); pump()
check(text(of: doc) == mibText, "SEL-07", "um ⌘Z desfaz a substituição por acessibilidade")

// ═════ IME: o texto marcado não entra na acessibilidade antes de confirmado ═════
_ = setAttr(el, kAXSelectedTextRangeAttribute, axRange(NSRange(location: range11!.location, length: 0))); pump()
vp.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)); pump()
check(int(attr(el, kAXNumberOfCharactersAttribute)) == mibText.utf16.count && nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: range11!.location, length: 0),
      "IME-01", "durante a composição, a acessibilidade mostra o documento (sem o texto marcado)")
vp.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0)); pump()
check(int(attr(el, kAXNumberOfCharactersAttribute)) == mibText.utf16.count + 2 && nsRange(attr(el, kAXSelectedTextRangeAttribute)) == NSRange(location: range11!.location + 2, length: 0), "IME-02", "depois de confirmar, o texto e o cursor aparecem")
vp.undo(nil); pump()

// Tempos das consultas (1 MiB), pela API de acessibilidade (sem a comunicação entre processos).
var times: [String: Double] = [:]
times["AXNumberOfCharacters"] = timed { _ = attr(el, kAXNumberOfCharactersAttribute) }.1
times["AXValue (visível)"] = timed { _ = attr(el, kAXValueAttribute) }.1
times["AXStringForRange (linha)"] = timed { _ = param(el, kAXStringForRangeParameterizedAttribute, axRange(range11!)) }.1
times["AXBoundsForRange"] = timed { _ = param(el, kAXBoundsForRangeParameterizedAttribute, axRange(NSRange(location: idx("Olá"), length: 1))) }.1
times["AXRangeForIndex"] = timed { _ = param(el, kAXRangeForIndexParameterizedAttribute, idx("🚀") as NSNumber) }.1
print("     1 MiB, tempos: " + times.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f ms", $0.key, $0.value) }.joined(separator: "; "))
wc.window?.close()

// ═════ LL: linha de 100 mil caracteres ═════
var long = ""
var units = 0
let pieces = ["abc ", "ação ", "漢字 ", "🎉", "e\u{301}", "👩\u{200D}💻 ", "🇧🇷 ", "\u{1100}\u{1161}\u{11A8} "]
var kk = 0
while units < 100_000 { let u = pieces[kk % pieces.count]; long += u; units += u.count; kk += 1 }
let longText = "antes\n" + long + "\ndepois\n"
let (wcL, vpL, docL, elL) = openController(write("longa.txt", Array(longText.utf8)))
let rLong = nsRange(param(elL, kAXRangeForLineParameterizedAttribute, 1 as NSNumber))
check(rLong == NSRange(location: 6, length: long.utf16.count + 1), "LL-01", "AXRangeForLine cobre a linha inteira (\(rLong?.length ?? -1) UTF-16)")
let (longString, tString) = timed { string(param(elL, kAXStringForRangeParameterizedAttribute, axRange(rLong!))) }
check(longString == long + "\n", "LL-02", String(format: "AXStringForRange da linha inteira exato (%.1f ms)", tString))
// Coluna 1.000 e meio da linha. LL-03 (definição da PoC-1): com o cursor lá, o retângulo
// dele por acessibilidade em menos de 100 ms, e dentro da janela. Também registrados: o
// tempo de levar o cursor até lá e o de um intervalo ainda não medido (frio).
for (name, col) in [("coluna 1.000", 1000), ("meio da linha", long.utf16.count / 2)] {
    let u = 6 + col
    let charRange = nsRange(param(elL, kAXRangeForIndexParameterizedAttribute, u as NSNumber))!
    let coldProbe = nsRange(param(elL, kAXRangeForIndexParameterizedAttribute, (u + 400) as NSNumber))!
    let (_, tCold) = timed { cgRect(param(elL, kAXBoundsForRangeParameterizedAttribute, axRange(coldProbe))) }
    let (_, tMove) = timed { _ = setAttr(elL, kAXSelectedTextRangeAttribute, axRange(NSRange(location: charRange.location, length: 0))) }
    pump(0.1)
    for _ in 0..<100 { if !vpL.lastFrame.deferred { break }; vpL.needsDisplay = true; vpL.displayIfNeeded(); pump(0.02) }
    let (bounds, tCaret) = timed { cgRect(param(elL, kAXBoundsForRangeParameterizedAttribute, axRange(charRange))) }
    let winTop = axScreenHeight - wcL.window!.frame.maxY
    let inWindow = bounds.map { $0.minX >= wcL.window!.frame.minX && $0.maxX <= wcL.window!.frame.maxX && $0.minY >= winTop && $0.maxY <= winTop + wcL.window!.frame.height } ?? false
    check(bounds != nil && tCaret < 100 && inWindow, "LL-03", String(format: "%@: retângulo do cursor por acessibilidade em %.2f ms, dentro da janela", name, tCaret))
    print(String(format: "     LL %@: levar o cursor até lá %.1f ms; AXBoundsForRange no cursor %.2f ms; num trecho ainda não medido %.1f ms (orçamento do R3: 2 ms)", name, tMove, tCaret, tCold))
}
// Caracteres compostos no meio da linha longa.
let mid = long.utf16.count / 2
let midChar = nsRange(param(elL, kAXRangeForIndexParameterizedAttribute, (6 + mid) as NSNumber))!
let expected = { () -> NSRange in
    var u = 0
    for ch in long { let l = ch.utf16.count; if mid < u + l { return NSRange(location: 6 + u, length: l) }; u += l }
    return NSRange()
}()
check(midChar == expected, "LL-04", "AXRangeForIndex no meio da linha longa = caractere inteiro \(midChar)")
let (_, tLongSel) = timed { _ = setAttr(elL, kAXSelectedTextRangeAttribute, axRange(NSRange(location: 6 + 50_000, length: 4))) }
check(string(attr(elL, kAXSelectedTextAttribute))?.utf16.count ?? 0 >= 4, "LL-05", String(format: "seleção por acessibilidade na linha longa (%.1f ms)", tLongSel))
wcL.window?.close()
_ = docL

// ═════ BIG: 100 MiB ═════
let bigLine = Array("    let ação = \"漢字 🎉\"; // comentário com texto\r\n".utf8)
var big = [UInt8](); big.reserveCapacity(100 << 20)
while big.count + bigLine.count <= 100 << 20 { big += bigLine }
let bigURL = write("100mib.txt", big)
let bigU16 = String(decoding: big, as: UTF8.self).utf16.count
big = []
let (wcB, _, docB, elB) = openController(bigURL)
let (nChars, tN) = timed { int(attr(elB, kAXNumberOfCharactersAttribute)) }
check(nChars == bigU16, "BIG-01", String(format: "AXNumberOfCharacters = %d (%.2f ms)", nChars ?? -1, tN))
let (value, tValue) = timed { string(attr(elB, kAXValueAttribute)) }
check(value != nil && (value?.utf16.count ?? Int.max) < 10_000 && tValue < 50, "BIG-02", String(format: "AXValue só com o visível: %d caracteres em %.2f ms (o valor completo levaria a montar 100 MiB)", value?.utf16.count ?? -1, tValue))
let lastLine = docB.lineCount - 2
let (lastRange, tRange) = timed { nsRange(param(elB, kAXRangeForLineParameterizedAttribute, lastLine as NSNumber)) }
let (lastText, tText) = timed { lastRange.flatMap { string(param(elB, kAXStringForRangeParameterizedAttribute, axRange($0))) } }
check(lastText == String(decoding: bigLine, as: UTF8.self), "BIG-03", String(format: "última linha: AXRangeForLine %.2f ms, AXStringForRange %.2f ms, texto exato", tRange, tText))
let (lineOf, tLineOf) = timed { int(param(elB, kAXLineForIndexParameterizedAttribute, (bigU16 - 5) as NSNumber)) }
check(lineOf == lastLine, "BIG-04", String(format: "AXLineForIndex perto do fim = %d (%.2f ms)", lineOf ?? -1, tLineOf))
let (_, tSet) = timed { _ = setAttr(elB, kAXSelectedTextRangeAttribute, axRange(NSRange(location: lastRange!.location + 4, length: 0))) }
pump(0.1)
let (insertion, tIns) = timed { int(attr(elB, kAXInsertionPointLineNumberAttribute)) }
let (bBig, tBounds) = timed { cgRect(param(elB, kAXBoundsForRangeParameterizedAttribute, axRange(NSRange(location: lastRange!.location + 4, length: 1)))) }
check(insertion == lastLine && bBig != nil, "BIG-05", String(format: "cursor no fim por acessibilidade (%.2f ms), linha do cursor (%.2f ms), limites (%.2f ms)", tSet, tIns, tBounds))
wcB.window?.close()

print("\nE7: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
