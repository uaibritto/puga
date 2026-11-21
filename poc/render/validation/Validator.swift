// PoC-1 — Validador externo de método de entrada e acessibilidade.
//
// Ferramenta de teste descartável, compilada à parte do app (modo Swift 5).
// Abre o app da PoC no modo interativo e o dirige como um usuário faria:
// - teclas reais enviadas ao processo do app (CGEvent.postToPid), que passam
//   pelo WindowServer, pelo AppKit e pelo método de entrada do sistema;
// - leitura da árvore de acessibilidade pela mesma API que o VoiceOver usa
//   (AXUIElement), incluindo as notificações que o VoiceOver escuta;
// - lista de janelas do sistema, para localizar a janela de candidatos do
//   método de entrada (que pertence a outro processo).
//
// Requer que o processo que o executa tenha permissão de Acessibilidade.
// Não altera nenhum ajuste do sistema: a fonte de entrada japonesa é
// selecionada só dentro do app (NSTextInputContext), e apenas se já estiver
// habilitada pelo usuário.
//
// Uso: Validator <app> <coretext|textkit2> <pasta de evidências>

import AppKit
import ApplicationServices

// MARK: - Resultados

enum Outcome: String {
    case passed = "APROVADO"
    case failed = "REPROVADO"
    case notRun = "NÃO EXECUTADO"
    case human = "VALIDAÇÃO HUMANA"
}

struct TestResult {
    let identifier: String
    let name: String
    let outcome: Outcome
    let evidence: String
}

var results: [TestResult] = []
var currentEditor = ""

func record(_ identifier: String, _ name: String, _ outcome: Outcome, _ evidence: String) {
    let result = TestResult(identifier: identifier, name: name, outcome: outcome, evidence: evidence)
    results.append(result)
    print("| \(currentEditor) | \(identifier) | \(name) | \(outcome.rawValue) | \(evidence.replacingOccurrences(of: "|", with: "\\|")) |")
    fflush(stdout)
}

func check(_ identifier: String, _ name: String, _ condition: Bool, _ evidence: String) {
    record(identifier, name, condition ? .passed : .failed, evidence)
}

// MARK: - Run loop

/// Deixa o run loop girar: entrega os callbacks de notificação de acessibilidade.
func settle(_ seconds: Double = 0.25) {
    CFRunLoopRunInMode(.defaultMode, seconds, false)
}

// MARK: - Acessibilidade

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value as? T
}

func rangeValue(_ value: AnyObject?) -> CFRange? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
}

func rectValue(_ value: AnyObject?) -> CGRect? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var rect = CGRect.zero
    return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
}

func parameterized(_ element: AXUIElement, _ name: String, _ parameter: AnyObject) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success else { return nil }
    return value
}

func axRange(_ location: Int, _ length: Int) -> AXValue {
    var range = CFRange(location: location, length: length)
    return AXValueCreate(.cfRange, &range)!
}

func selectedRange(_ element: AXUIElement) -> CFRange? {
    rangeValue(attribute(element, kAXSelectedTextRangeAttribute) as AnyObject?)
}

func setSelectedRange(_ element: AXUIElement, _ location: Int, _ length: Int = 0) {
    AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange(location, length))
}

func lineRange(_ element: AXUIElement, _ line: Int) -> CFRange? {
    rangeValue(parameterized(element, kAXRangeForLineParameterizedAttribute, line as NSNumber))
}

func string(_ element: AXUIElement, _ location: Int, _ length: Int) -> String? {
    parameterized(element, kAXStringForRangeParameterizedAttribute, axRange(location, length)) as? String
}

func bounds(_ element: AXUIElement, _ location: Int, _ length: Int) -> CGRect? {
    rectValue(parameterized(element, kAXBoundsForRangeParameterizedAttribute, axRange(location, length)))
}

/// Notificações recebidas do app, na ordem (o VoiceOver depende delas).
var receivedNotifications: [String] = []

let observerCallback: AXObserverCallback = { _, _, notification, _ in
    receivedNotifications.append(notification as String)
}

// MARK: - Teclado

let eventSource = CGEventSource(stateID: .privateState)

enum Key {
    static let a: CGKeyCode = 0, e: CGKeyCode = 14, h: CGKeyCode = 4, i: CGKeyCode = 34
    static let n: CGKeyCode = 45, o: CGKeyCode = 31, two: CGKeyCode = 19
    static let space: CGKeyCode = 49, returnKey: CGKeyCode = 36, delete: CGKeyCode = 51
    static let left: CGKeyCode = 123, right: CGKeyCode = 124, down: CGKeyCode = 125, up: CGKeyCode = 126
}

func post(_ pid: pid_t, _ code: CGKeyCode, characters: String? = nil, flags: CGEventFlags = [], down: Bool, autorepeat: Bool = false) {
    guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down) else { return }
    event.flags = flags
    if let characters {
        let utf16 = Array(characters.utf16)
        event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
    }
    if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    event.postToPid(pid)
}

/// Caminho de evento de hardware (HID): entregue ao app em primeiro plano.
/// Só envia se o app sob teste estiver na frente; caso contrário, não envia
/// nada, para nunca digitar em outro aplicativo do usuário.
@discardableResult
func postHID(_ pid: pid_t, _ code: CGKeyCode, characters: String? = nil, down: Bool, autorepeat: Bool = false) -> Bool {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down) else { return false }
    if let characters {
        let utf16 = Array(characters.utf16)
        event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
    }
    if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    event.post(tap: .cghidEventTap)
    return true
}

func tap(_ pid: pid_t, _ code: CGKeyCode, _ characters: String? = nil, flags: CGEventFlags = [], wait: Double = 0.12) {
    post(pid, code, characters: characters, flags: flags, down: true)
    post(pid, code, characters: characters, flags: flags, down: false)
    settle(wait)
}

func type(_ pid: pid_t, _ text: String) {
    // Um evento por caractere (grafema), com o texto Unicode explícito.
    for character in text { tap(pid, 0, String(character)) }
}

// MARK: - Janelas de outros processos

struct ForeignWindow: Equatable {
    let owner: String
    let number: Int
    let bounds: CGRect   // coordenadas globais com origem no topo, como no CGWindowList
}

/// Pid do app sob teste: as janelas consideradas são as dele (a janela de
/// candidatos pode ser hospedada no próprio app) e as de processos de método
/// de entrada. Janelas de outros apps do usuário (menu de status, Central de
/// Controle) são ignoradas para não gerar falsos positivos.
var appUnderTestPID: pid_t = 0

func isInputMethodWindow(owner: String, ownerPID: pid_t) -> Bool {
    if ownerPID == appUnderTestPID { return true }
    let lowered = owner.lowercased()
    return ["input", "japanese", "kotoeri", "pressandhold", "candidate"].contains { lowered.contains($0) }
}

func foreignWindows(excluding pid: pid_t?) -> [ForeignWindow] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { info in
        guard let owner = info[kCGWindowOwnerName as String] as? String,
              let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID != pid,
              isInputMethodWindow(owner: owner, ownerPID: ownerPID),
              let number = info[kCGWindowNumber as String] as? Int,
              let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsInfo) else { return nil }
        return ForeignWindow(owner: owner, number: number, bounds: rect)
    }
}

/// Converte um retângulo do Cocoa (origem embaixo, tela principal) para o
/// sistema do CGWindowList e do AX (origem no topo).
func topLeftRect(fromCocoa rect: CGRect) -> CGRect {
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
}

func describe(_ rect: CGRect) -> String {
    "(x \(Int(rect.minX)), y \(Int(rect.minY)), \(Int(rect.width))×\(Int(rect.height)))"
}

// MARK: - App sob teste

final class AppUnderTest {
    let process = Process()
    let pid: pid_t
    let application: AXUIElement
    var editor: AXUIElement!
    var observer: AXObserver?
    let evidenceDirectory: URL
    let label: String

    init?(appPath: String, editorKind: String, document: String, evidenceDirectory: URL) {
        self.evidenceDirectory = evidenceDirectory
        label = "\(editorKind)-\(document)"
        process.executableURL = URL(fileURLWithPath: appPath)
        process.arguments = ["--interactive", editorKind, document]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        pid = process.processIdentifier
        appUnderTestPID = pid
        application = AXUIElementCreateApplication(pid)

        // Espera a janela e o editor focado aparecerem na árvore de acessibilidade.
        for _ in 0..<100 {
            settle(0.2)
            NSRunningApplication(processIdentifier: pid)?.activate()
            if let focused: AXUIElement = attribute(application, kAXFocusedUIElementAttribute) {
                editor = focused
                break
            }
        }
        guard editor != nil else { process.terminate(); return nil }

        var createdObserver: AXObserver?
        if AXObserverCreate(pid, observerCallback, &createdObserver) == .success, let createdObserver {
            observer = createdObserver
            for name in [kAXValueChangedNotification, kAXSelectedTextChangedNotification, kAXFocusedUIElementChangedNotification] {
                AXObserverAddNotification(createdObserver, editor, name as CFString, nil)
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(createdObserver), .defaultMode)
        }
        settle(0.5)
    }

    func terminate() {
        process.terminate()
        process.waitUntilExit()
    }

    func send(_ name: String, _ object: String) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(name), object: object, userInfo: nil, deliverImmediately: true)
    }

    /// Estado do NSTextInputClient, despejado pelo próprio app.
    func inputState() -> [String: Any] {
        let path = evidenceDirectory.appendingPathComponent("state-\(label).json").path
        try? FileManager.default.removeItem(atPath: path)
        send("dev.orka.poc.dumpState", path)
        for _ in 0..<20 {
            settle(0.1)
            if let data = FileManager.default.contents(atPath: path),
               let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return state }
        }
        return [:]
    }

    @discardableResult
    func snapshot(_ name: String) -> String {
        let file = evidenceDirectory.appendingPathComponent("\(label)-\(name).png")
        try? FileManager.default.removeItem(at: file)
        send("dev.orka.poc.snapshot", file.path)
        for _ in 0..<20 {
            settle(0.1)
            if FileManager.default.fileExists(atPath: file.path) { return file.lastPathComponent }
        }
        return "(captura falhou)"
    }

    var caret: Int { selectedRange(editor)?.location ?? -1 }
    var insertionLine: Int { attribute(editor, kAXInsertionPointLineNumberAttribute) as Int? ?? -1 }

    func lineText(_ line: Int) -> String {
        guard let range = lineRange(editor, line) else { return "" }
        return string(editor, range.location, range.length) ?? ""
    }

    func caretColumnText(before count: Int) -> String {
        let location = caret
        return string(editor, max(0, location - count), min(count, location)) ?? ""
    }
}

// MARK: - Testes

let japaneseRomaji = "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese"

func runAccessibilityAndKeyboardTests(_ app: AppUnderTest) {
    let editor = app.editor!
    let role: String? = attribute(editor, kAXRoleAttribute)
    let roleDescription: String? = attribute(editor, kAXRoleDescriptionAttribute)
    let label: String? = attribute(editor, kAXDescriptionAttribute) ?? attribute(editor, kAXTitleAttribute)
    check("AX-01", "editor é o elemento focado e tem papel de área de texto", role == kAXTextAreaRole,
          "AXRole = \(role ?? "nil"), AXRoleDescription = \(roleDescription ?? "nil")")
    record("AX-02", "editor tem rótulo para o VoiceOver anunciar", (label?.isEmpty == false) ? .passed : .failed,
           "AXDescription/AXTitle = \(label ?? "nil")")
    let characters: Int? = attribute(editor, kAXNumberOfCharactersAttribute)
    check("AX-03", "número de caracteres exposto", (characters ?? 0) > 0, "AXNumberOfCharacters = \(characters ?? -1)")

    // Posiciona o cursor no início da linha 10 pela própria API de acessibilidade.
    guard let line10 = lineRange(editor, 10) else {
        record("AX-04", "posicionar o cursor por acessibilidade", .failed, "AXRangeForLine(10) indisponível")
        return
    }
    setSelectedRange(editor, line10.location)
    settle(0.3)
    check("AX-04", "posicionar o cursor por acessibilidade (AXSelectedTextRange)",
          app.caret == line10.location && app.insertionLine == 10,
          "cursor \(app.caret), linha \(app.insertionLine), esperado \(line10.location) / linha 10")

    // Teclas reais.
    receivedNotifications.removeAll()
    type(app.pid, "abc")
    let afterTyping = app.lineText(10)
    check("KB-01", "digitar com teclas reais insere o texto", afterTyping.hasPrefix("abc"),
          "linha 10 = \(afterTyping.prefix(30))…")
    check("AX-05", "notificação AXValueChanged ao digitar", receivedNotifications.contains(kAXValueChangedNotification),
          "notificações: \(Set(receivedNotifications).sorted())")

    receivedNotifications.removeAll()
    tap(app.pid, Key.down, flags: [.maskNumericPad, .maskSecondaryFn])
    let lineAfterDown = app.insertionLine
    let spokenLine = app.lineText(lineAfterDown)
    check("NAV-01", "seta para baixo move o cursor para a próxima linha", lineAfterDown == 11, "linha \(lineAfterDown)")
    check("AX-06", "notificação AXSelectedTextChanged ao mover o cursor",
          receivedNotifications.contains(kAXSelectedTextChangedNotification), "notificações: \(Set(receivedNotifications).sorted())")
    check("AX-07", "texto da linha do cursor disponível (o que o VoiceOver lê ao navegar por linha)",
          !spokenLine.isEmpty, "AXStringForRange(AXRangeForLine(\(lineAfterDown))) = \(spokenLine.trimmingCharacters(in: .newlines).prefix(50))")

    tap(app.pid, Key.up, flags: [.maskNumericPad, .maskSecondaryFn])
    check("NAV-02", "seta para cima volta para a linha anterior", app.insertionLine == 10, "linha \(app.insertionLine)")

    // Cursor depois de "abc" (coluna 3) e movimento horizontal.
    setSelectedRange(editor, line10.location + 3)
    settle(0.2)
    tap(app.pid, Key.left, flags: [.maskNumericPad, .maskSecondaryFn])
    check("NAV-03", "seta para a esquerda move um caractere", app.caret == line10.location + 2,
          "cursor \(app.caret), esperado \(line10.location + 2)")

    // Emoji com ZWJ: 5 unidades UTF-16, um único grafema.
    setSelectedRange(editor, line10.location)
    settle(0.2)
    type(app.pid, "👩‍💻")
    let afterEmoji = app.caret
    tap(app.pid, Key.left, flags: [.maskNumericPad, .maskSecondaryFn])
    check("NAV-04", "seta para a esquerda atravessa o emoji inteiro (grafema)", app.caret == line10.location,
          "cursor \(afterEmoji) → \(app.caret), esperado \(line10.location)")
    setSelectedRange(editor, afterEmoji)
    settle(0.2)
    tap(app.pid, Key.delete, "\u{7f}")
    check("KB-02", "backspace apaga o emoji inteiro", app.lineText(10).hasPrefix("abc"),
          "linha 10 = \(app.lineText(10).prefix(20))…")

    // Seleção com Shift+seta.
    setSelectedRange(editor, line10.location)
    settle(0.2)
    receivedNotifications.removeAll()
    for _ in 0..<3 { tap(app.pid, Key.right, flags: [.maskShift, .maskNumericPad, .maskSecondaryFn]) }
    let selection = selectedRange(editor)
    let selectedText: String? = attribute(editor, kAXSelectedTextAttribute)
    check("SEL-01", "Shift+seta seleciona 3 caracteres", selection?.length == 3, "AXSelectedTextRange = \(selection.map { "{\($0.location), \($0.length)}" } ?? "nil")")
    check("SEL-02", "texto selecionado exposto à acessibilidade", selectedText == "abc", "AXSelectedText = \(selectedText ?? "nil")")
    let selectionShot = app.snapshot("selecao")
    record("SEL-03", "seleção desenhada (evidência visual)", .human, "captura \(selectionShot); conferida pelo agente, ver relatório")
    type(app.pid, "X")
    check("SEL-04", "digitar substitui a seleção", app.lineText(10).hasPrefix("X") && !app.lineText(10).hasPrefix("Xabc"),
          "linha 10 = \(app.lineText(10).prefix(20))…")
}

func runPressAndHoldTest(_ app: AppUnderTest) {
    let editor = app.editor!
    let accents: Set<Character> = ["è", "é", "ê", "ë", "ē", "ė", "ę"]

    // Duas variantes de entrega: direto ao processo, e pelo caminho de hardware (HID).
    for (variant, line) in [("processo", 12), ("HID", 16)] {
        guard let range = lineRange(editor, line) else { continue }
        setSelectedRange(editor, range.location)
        NSRunningApplication(processIdentifier: app.pid)?.activate()
        settle(0.5)
        let windowsBefore = foreignWindows(excluding: nil)
        let send: (Bool, Bool) -> Bool = { down, repeating in
            if variant == "HID" { return postHID(app.pid, Key.e, characters: "e", down: down, autorepeat: repeating) }
            post(app.pid, Key.e, characters: "e", down: down, autorepeat: repeating)
            return true
        }
        guard send(true, false) else {
            record("IME-01-\(variant)", "pressione e segure (\(variant)): menu de acentos", .notRun, "app não estava em primeiro plano; nada foi enviado")
            continue
        }
        settle(0.45)
        for _ in 0..<15 { _ = send(true, true); settle(0.05) }
        let whileHeld = foreignWindows(excluding: nil).filter { !windowsBefore.contains($0) }
        _ = send(false, false)
        settle(0.5)
        let afterRelease = foreignWindows(excluding: nil).filter { !windowsBefore.contains($0) }
        let popup = whileHeld + afterRelease.filter { !whileHeld.contains($0) }
        app.snapshot("pressione-e-segure-\(variant)")
        let caretBounds = bounds(editor, app.caret, 0) ?? .null
        if variant == "HID" { postHID(app.pid, Key.two, characters: "2", down: true); postHID(app.pid, Key.two, characters: "2", down: false); settle(0.5) }
        else { tap(app.pid, Key.two, "2", wait: 0.5) }
        let inserted = string(editor, range.location, 3) ?? ""
        let gotAccent = inserted.first.map { accents.contains($0) } ?? false
        check("IME-01-\(variant)", "pressione e segure (\(variant)): menu de acentos aparece", !popup.isEmpty,
              popup.isEmpty ? "nenhuma janela nova (durante nem depois)" : popup.map { "\($0.owner) \(describe($0.bounds))" }.joined(separator: "; "))
        if let window = popup.first, !caretBounds.isNull {
            let horizontal = abs(window.bounds.midX - caretBounds.midX) < 250
            let vertical = window.bounds.maxY <= caretBounds.minY + 4 || window.bounds.minY >= caretBounds.maxY - 4
            check("IME-02-\(variant)", "pressione e segure (\(variant)): menu junto ao cursor", horizontal && vertical,
                  "menu \(describe(window.bounds)), cursor \(describe(caretBounds))")
        }
        check("IME-03-\(variant)", "pressione e segure (\(variant)): \"2\" substitui \"e\" pelo acento", gotAccent,
              "início da linha \(line) = \"\(inserted)\"")
    }
}

func runJapaneseTest(_ app: AppUnderTest, longLine: Bool) {
    let editor = app.editor!
    let prefix = longLine ? "LL-" : ""
    let state = app.inputState()
    let available = state["availableInputSources"] as? [String] ?? []
    guard available.contains(japaneseRomaji) else {
        record("\(prefix)JA-00", "japonês (Kotoeri Romaji) disponível para o app", .notRun,
               "fonte instalada, mas não habilitada no sistema; habilitadas: \(available.joined(separator: ", "))")
        return
    }
    app.send("dev.orka.poc.selectInputSource", japaneseRomaji)
    settle(0.5)

    if longLine {
        // Cursor 1.000 caracteres para dentro da linha de 100 mil caracteres.
        guard let long = lineRange(editor, 84) else { return }
        setSelectedRange(editor, long.location + 1_000)
    } else {
        guard let line14 = lineRange(editor, 14) else { return }
        setSelectedRange(editor, line14.location)
    }
    settle(0.4)
    let start = app.caret
    // Inclui as janelas do próprio app: a janela de candidatos pode ser hospedada nele.
    let windowsBefore = foreignWindows(excluding: nil)

    // Caminho de hardware (HID), só com o código da tecla física, como um
    // teclado real: eventos entregues direto ao processo e com o texto Unicode
    // preenchido não passaram pelo método de entrada (ver relatório, seção 7).
    NSRunningApplication(processIdentifier: app.pid)?.activate()
    settle(0.4)
    func physical(_ code: CGKeyCode, wait: Double) -> Bool {
        guard postHID(app.pid, code, down: true) else { return false }
        postHID(app.pid, code, down: false)
        settle(wait)
        return true
    }
    for code in [Key.n, Key.i, Key.h, Key.o, Key.n] {
        // O método de entrada é assíncrono; na linha longa do Core Text cada
        // consulta de posição leva segundos, por isso esperas generosas.
        guard physical(code, wait: longLine ? 1.5 : 0.4) else {
            record("\(prefix)JA-01", "japonês: \"nihon\" vira texto marcado em hiragana", .notRun, "app não estava em primeiro plano; nada foi enviado")
            return
        }
    }
    settle(longLine ? 6.0 : 1.0)
    let composing = app.inputState()
    let markedText = composing["markedText"] as? String ?? ""
    check("\(prefix)JA-01", "japonês: \"nihon\" vira texto marcado em hiragana", markedText.contains("に") && markedText.contains("ほ"),
          "markedText = \(markedText), markedRange = {\(composing["markedLocation"] ?? "?"), \(composing["markedLength"] ?? "?")}")
    app.snapshot("\(prefix)japones-composicao")

    _ = physical(Key.space, wait: longLine ? 8.0 : 2.0)
    let converting = app.inputState()
    let convertedMarked = converting["markedText"] as? String ?? ""
    let candidates = foreignWindows(excluding: nil).filter { window in !windowsBefore.contains(window) }
    check("\(prefix)JA-02", "japonês: espaço converte para kanji (ainda marcado)", convertedMarked.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) },
          "markedText = \(convertedMarked)")
    app.snapshot("\(prefix)japones-conversao")

    let caretRectValues = converting["caretRect"] as? [Double] ?? []
    let windowValues = converting["windowFrame"] as? [Double] ?? []
    if caretRectValues.count == 4, windowValues.count == 4 {
        let caret = topLeftRect(fromCocoa: CGRect(x: caretRectValues[0], y: caretRectValues[1], width: caretRectValues[2], height: caretRectValues[3]))
        let window = topLeftRect(fromCocoa: CGRect(x: windowValues[0], y: windowValues[1], width: windowValues[2], height: windowValues[3]))
        check("\(prefix)JA-03", "japonês: retângulo do texto marcado (firstRect) dentro da janela do editor", window.insetBy(dx: -2, dy: -2).contains(caret.origin),
              "firstRect \(describe(caret)), janela \(describe(window))")
        if candidates.isEmpty {
            record("\(prefix)JA-04", "japonês: janela de candidatos aparece", .failed, "nenhuma janela nova (de qualquer processo) após o espaço")
        } else {
            let nearest = candidates.min { abs($0.bounds.minY - caret.maxY) < abs($1.bounds.minY - caret.maxY) }!
            record("\(prefix)JA-04", "japonês: janela de candidatos aparece", .passed, candidates.map { "\($0.owner) \(describe($0.bounds))" }.joined(separator: "; "))
            let horizontal = abs(nearest.bounds.minX - caret.minX) < 300
            let vertical = abs(nearest.bounds.minY - caret.maxY) < 60 || abs(nearest.bounds.maxY - caret.minY) < 60
            check("\(prefix)JA-05", "japonês: janela de candidatos junto ao texto marcado", horizontal && vertical,
                  "candidatos \(describe(nearest.bounds)), texto marcado \(describe(caret))")
        }
    }

    _ = physical(Key.returnKey, wait: longLine ? 8.0 : 2.0)
    var committed = app.inputState()
    var returnPresses = 1
    if (committed["hasMarkedText"] as? Bool) == true {
        // Com a lista de sugestões aberta, o primeiro Enter escolhe o item; o
        // segundo confirma. Registrado na evidência.
        _ = physical(Key.returnKey, wait: longLine ? 8.0 : 2.0)
        committed = app.inputState()
        returnPresses = 2
    }
    // Compara com o que estava em composição imediatamente antes do Enter
    // (kanji, se o espaço converteu; hiragana, se não).
    let expected = convertedMarked.isEmpty ? markedText : convertedMarked
    let expectedLength = (expected as NSString).length
    let insertedText = string(editor, start, expectedLength) ?? ""
    let stillMarked = (committed["hasMarkedText"] as? Bool) ?? true
    check("\(prefix)JA-06", "japonês: Enter confirma e insere no documento o texto composto", !stillMarked && !expected.isEmpty && insertedText == expected,
          "esperado = \(expected), inserido = \(insertedText), hasMarkedText = \(stillMarked), Enter pressionado \(returnPresses)×")
    let caretAfter = app.caret
    check("\(prefix)JA-07", "japonês: cursor depois do texto confirmado", caretAfter == start + expectedLength,
          "cursor \(start) → \(caretAfter), esperado \(start + expectedLength)")
    app.snapshot("\(prefix)japones-confirmado")
    // Devolve o app ao teclado padrão do sistema.
    app.send("dev.orka.poc.selectInputSource", (committed["availableInputSources"] as? [String])?.first ?? "")
    settle(0.3)
}

func runLongLineTests(_ app: AppUnderTest) {
    let editor = app.editor!
    guard let long = lineRange(editor, 84) else {
        record("LL-01", "linha longa acessível", .failed, "AXRangeForLine(84) indisponível")
        return
    }
    check("LL-01", "linha longa: AXRangeForLine cobre a linha inteira", long.length > 100_000, "tamanho \(long.length) UTF-16")
    // O padrão da API é ~6 s; aumentado para distinguir "lento" de "ausente".
    AXUIElementSetMessagingTimeout(editor, 30)
    setSelectedRange(editor, long.location + 1_000)
    settle(1.0)
    let boundsStart = Date()
    let caretBounds = bounds(editor, app.caret, 0)
    let boundsSeconds = Date().timeIntervalSince(boundsStart)
    check("LL-03", "linha longa: retângulo do cursor via acessibilidade responde em menos de 100 ms", caretBounds != nil && boundsSeconds < 0.1,
          String(format: "AXBoundsForRange levou %.2f s (%@)", boundsSeconds, caretBounds != nil ? "com resposta" : "sem resposta"))
    let windowFrame: CGRect? = {
        guard let window: AXUIElement = attribute(app.application, kAXFocusedWindowAttribute),
              let position = attribute(window, kAXPositionAttribute) as AXValue?,
              let size = attribute(window, kAXSizeAttribute) as AXValue? else { return nil }
        var point = CGPoint.zero, dimensions = CGSize.zero
        AXValueGetValue(position, .cgPoint, &point)
        AXValueGetValue(size, .cgSize, &dimensions)
        return CGRect(origin: point, size: dimensions)
    }()
    if let caretBounds, let windowFrame {
        check("LL-02", "linha longa: cursor na coluna 1.000 fica visível (rolagem horizontal)", windowFrame.contains(caretBounds.origin),
              "cursor \(describe(caretBounds)), janela \(describe(windowFrame))")
    } else {
        record("LL-02", "linha longa: cursor na coluna 1.000 fica visível (rolagem horizontal)", .failed, "sem retângulo do cursor ou da janela")
    }
    app.snapshot("linha-longa")
    runJapaneseTest(app, longLine: true)
}

// MARK: - Principal

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    print("uso: Validator <app> <coretext|textkit2> <pasta de evidências>")
    exit(2)
}
guard AXIsProcessTrusted() else {
    print("Este processo não tem permissão de Acessibilidade.")
    exit(3)
}
let appPath = arguments[1]
let editorKind = arguments[2]
let evidence = URL(fileURLWithPath: arguments[3])
try? FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
currentEditor = editorKind == "coretext" ? "Core Text" : "TextKit 2"

if let app = AppUnderTest(appPath: appPath, editorKind: editorKind, document: "1mib", evidenceDirectory: evidence) {
    runAccessibilityAndKeyboardTests(app)
    runPressAndHoldTest(app)
    runJapaneseTest(app, longLine: false)
    app.terminate()
} else {
    record("APP-01", "abrir o app e encontrar o editor focado", .failed, "editor não apareceu na árvore de acessibilidade")
}

if let app = AppUnderTest(appPath: appPath, editorKind: editorKind, document: "longline", evidenceDirectory: evidence) {
    runLongLineTests(app)
    app.terminate()
}

record("VO-01", "VoiceOver real: fala, foco e navegação", .human,
       "VoiceOver desligado; ligá-lo é um ajuste de acessibilidade do sistema (ver relatório)")
