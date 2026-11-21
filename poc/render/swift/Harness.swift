// PoC-1 — Harness roteirizado, executado dentro do próprio app.
//
// Cada execução mede um editor com um documento, em processo isolado
// (memória e caches não se misturam entre combinações).
//
// O que é medido:
// - "tecla": evento sintético de teclado enviado pela janela (passa pelo
//   método de entrada e pelo interpretKeyEvents, como uma tecla real), até o
//   fim do layout e do desenho. Como as views têm camada (layer-backed), o
//   desenho só acontece no commit do Core Animation: por isso cada medição
//   termina com `CATransaction.flush()`. Não inclui a composição pelo
//   WindowServer nem a espera pelo próximo quadro da tela.
// - "rolagem": dirigida pelo display link (um passo por quadro do monitor);
//   mede o trabalho de cada quadro e conta quadros perdidos.

import AppKit
import QuartzCore

@MainActor
protocol EditorUnderTest: AnyObject {
    var name: String { get }
    var rootView: NSView { get }
    var scrollView: NSScrollView { get }
    var responder: NSView & NSTextInputClient { get }
    var utf16Length: Int { get }
    func placeCaret(utf16Offset: Int)
    func text(utf16Range: NSRange) -> String
}

extension CoreTextEditor: EditorUnderTest {
    var name: String { "Core Text" }
    var rootView: NSView { scrollView }
    var responder: NSView & NSTextInputClient { editorView }
    var utf16Length: Int { Int(editorView.document.utf16Length()) }
    func placeCaret(utf16Offset: Int) { editorView.moveCaret(toUTF16Offset: utf16Offset) }
    func text(utf16Range: NSRange) -> String {
        (try? editorView.document.textInUtf16Range(start: UInt64(utf16Range.location), end: UInt64(NSMaxRange(utf16Range)))) ?? ""
    }
}

extension TextKit2Editor: EditorUnderTest {
    var name: String { "TextKit 2" }
    var rootView: NSView { scrollView }
    var responder: NSView & NSTextInputClient { textView }
    var utf16Length: Int { textView.textStorage?.length ?? 0 }
    func placeCaret(utf16Offset: Int) {
        textView.setSelectedRange(NSRange(location: utf16Offset, length: 0))
        textView.scrollRangeToVisible(NSRange(location: utf16Offset, length: 0))
    }
    func text(utf16Range: NSRange) -> String {
        textView.textStorage?.mutableString.substring(with: utf16Range) ?? ""
    }
}

enum DocumentKind: String, CaseIterable {
    case small = "1mib"
    case large = "100mib"
    case longLine = "longline"

    var label: String {
        switch self {
        case .small: "1 MiB"
        case .large: "100 MiB"
        case .longLine: "linha de 100 mil caracteres"
        }
    }

    var testDocument: TestDocument {
        switch self {
        case .small: .sourceCode(minimumBytes: 1 << 20)
        case .large: .sourceCode(minimumBytes: 100 << 20)
        case .longLine: .longLine(characters: 100_000)
        }
    }
}

// MARK: - Medição

func nowNanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

/// Memória do processo como o Monitor de Atividade mostra ("phys_footprint").
func physicalFootprintBytes() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

func formatNanoseconds(_ value: UInt64) -> String {
    let value = Double(value)
    if value < 1_000 { return "\(Int(value)) ns" }
    if value < 1_000_000 { return String(format: "%.1f µs", value / 1_000) }
    return String(format: "%.2f ms", value / 1_000_000)
}

final class Report {
    let editor: String
    let document: String
    private(set) var lines: [String] = []

    init(editor: String, document: String) {
        self.editor = editor
        self.document = document
    }

    func samples(_ scenario: String, _ values: [UInt64], extra: String = "") {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return }
        func percentile(_ fraction: Double) -> UInt64 { sorted[Int((Double(sorted.count - 1) * fraction).rounded())] }
        emit("| \(editor) | \(document) | \(scenario) | \(formatNanoseconds(percentile(0.5))) | \(formatNanoseconds(percentile(0.99))) | \(formatNanoseconds(sorted.last!)) | \(sorted.count) | \(extra) |")
    }

    func value(_ scenario: String, _ value: String, extra: String = "") {
        emit("| \(editor) | \(document) | \(scenario) | \(value) | | | | \(extra) |")
    }

    func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        emit("| \(editor) | \(document) | verificação: \(name) | \(passed ? "OK" : "FALHOU") | | | | \(detail) |")
    }

    private func emit(_ line: String) {
        lines.append(line)
        print(line)
        fflush(stdout)
    }
}

/// Dispara uma closure a cada quadro do monitor (display link do macOS 14+).
@MainActor
final class FrameDriver: NSObject {
    private var link: CADisplayLink?
    private var onFrame: ((CADisplayLink) -> Bool)?
    private var continuation: CheckedContinuation<Void, Never>?

    func run(on view: NSView, _ onFrame: @escaping (CADisplayLink) -> Bool) async {
        self.onFrame = onFrame
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            let link = view.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        if onFrame?(link) != true {
            link.invalidate()
            self.link = nil
            onFrame = nil
            continuation?.resume()
            continuation = nil
        }
    }
}

// MARK: - Cenários

@MainActor
final class Harness {
    let window: NSWindow
    let editorKind: String
    let documentKind: DocumentKind
    let report: Report

    init(window: NSWindow, editorKind: String, documentKind: DocumentKind) {
        self.window = window
        self.editorKind = editorKind
        self.documentKind = documentKind
        report = Report(editor: editorKind == "coretext" ? "Core Text" : "TextKit 2", document: documentKind.label)
    }

    func run() async {
        let text = generateTestDocument(kind: documentKind.testDocument)
        let memoryBefore = physicalFootprintBytes()

        // Carga: criar o editor e desenhar o primeiro quadro.
        let loadStart = nowNanoseconds()
        let editor: EditorUnderTest
        if editorKind == "coretext" {
            editor = CoreTextEditor(document: EditorDocument(text: text))
        } else {
            editor = TextKit2Editor(text: text)
        }
        window.contentView = editor.rootView
        window.makeFirstResponder(editor.responder)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        if let textKit = editor as? TextKit2Editor { textKit.highlightVisibleText(); window.displayIfNeeded() }
        CATransaction.flush()
        report.samples("carregar e desenhar o primeiro quadro", [nowNanoseconds() - loadStart])
        let memoryAfter = physicalFootprintBytes()
        report.value("memória do editor (além do texto de origem)",
                     String(format: "%.0f MiB", Double(Int64(memoryAfter) - Int64(memoryBefore)) / 1_048_576),
                     extra: String(format: "texto de origem: %.0f MiB", Double(text.utf8.count) / 1_048_576))

        await pause()
        let caret = caretTarget(in: text)
        editor.placeCaret(utf16Offset: caret)
        window.displayIfNeeded()
        await pause()

        checkInputMethod(editor, at: caret)
        checkAccessibility(editor)

        await measureTyping(editor)
        await measureBackspace(editor)
        await measureSmoothScroll(editor)
        await measureJumpScroll(editor)
    }

    /// Meio do documento; no caso da linha longa, 1.000 caracteres para dentro dela.
    private func caretTarget(in text: String) -> Int {
        let nsText = text as NSString
        if documentKind == .longLine {
            let longLineStart = nsText.range(of: "    let value_🚀").location
            return nsText.rangeOfComposedCharacterSequence(at: longLineStart + 1_000).location
        }
        // `ORKA_CARET_FRACTION` (0–1) muda a posição do cursor no documento,
        // para testar se o custo da tecla depende da posição. Padrão: meio.
        let fraction = Double(ProcessInfo.processInfo.environment["ORKA_CARET_FRACTION"] ?? "") ?? 0.5
        let target = min(nsText.length - 1, Int(Double(nsText.length) * fraction))
        let line = nsText.lineRange(for: NSRange(location: target, length: 0))
        return line.location + min(4, max(0, line.length - 1))
    }

    /// Cenários lentos (TextKit 2 em 100 MiB) param após este tempo, com pelo
    /// menos 5 amostras, em vez de rodar por dezenas de minutos.
    private let scenarioTimeBudgetNanoseconds: UInt64 = 20_000_000_000

    private func withinBudget(since start: UInt64, samples: Int) -> Bool {
        samples < 5 || nowNanoseconds() - start < scenarioTimeBudgetNanoseconds
    }

    private func pause(milliseconds: UInt64 = 200) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private func keyEvent(characters: String, keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        )!
    }

    /// Uma tecla a cada ~16 ms (digitação muito rápida), deixando o run loop
    /// girar entre elas como numa digitação real.
    private func measureTyping(_ editor: EditorUnderTest) async {
        var samples: [UInt64] = []
        let typed = Array("let resultado = calcular(índice); ")
        let lengthBefore = editor.utf16Length
        let scenarioStart = nowNanoseconds()
        for index in 0..<300 where withinBudget(since: scenarioStart, samples: samples.count) {
            let character = String(typed[index % typed.count])
            let event = keyEvent(characters: character, keyCode: 0)
            let start = nowNanoseconds()
            window.sendEvent(event)
            window.displayIfNeeded()
            // Views com camada só desenham no commit do Core Animation: força-o aqui.
            CATransaction.flush()
            samples.append(nowNanoseconds() - start)
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        report.samples("tecla (evento → layout e desenho)", samples)
        report.check("\(samples.count) teclas inseridas no documento", editor.utf16Length == lengthBefore + samples.count,
                     "tamanho \(lengthBefore) → \(editor.utf16Length)")
    }

    private func measureBackspace(_ editor: EditorUnderTest) async {
        var samples: [UInt64] = []
        let lengthBefore = editor.utf16Length
        let scenarioStart = nowNanoseconds()
        for _ in 0..<100 where withinBudget(since: scenarioStart, samples: samples.count) {
            let event = keyEvent(characters: "\u{7f}", keyCode: 51)
            let start = nowNanoseconds()
            window.sendEvent(event)
            window.displayIfNeeded()
            // Views com camada só desenham no commit do Core Animation: força-o aqui.
            CATransaction.flush()
            samples.append(nowNanoseconds() - start)
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        report.samples("apagar (backspace)", samples)
        report.check("\(samples.count) caracteres apagados", editor.utf16Length == lengthBefore - samples.count,
                     "tamanho \(lengthBefore) → \(editor.utf16Length)")
    }

    /// Rolagem contínua rápida: 3 linhas por quadro durante 300 quadros.
    private func measureSmoothScroll(_ editor: EditorUnderTest) async {
        let clip = editor.scrollView.contentView
        clip.scroll(to: .zero)
        editor.scrollView.reflectScrolledClipView(clip)
        window.displayIfNeeded()
        await pause()

        var work: [UInt64] = []
        var previousTimestamp: CFTimeInterval?
        var missedFrames = 0
        var frame = 0
        let scenarioStart = nowNanoseconds()
        await FrameDriver().run(on: editor.rootView) { [window, self] link in
            if let previousTimestamp, link.timestamp - previousTimestamp > link.duration * 1.5 {
                missedFrames += Int(((link.timestamp - previousTimestamp) / link.duration).rounded()) - 1
            }
            previousTimestamp = link.timestamp
            let start = nowNanoseconds()
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y + 3 * EditorTheme.lineHeight))
            editor.scrollView.reflectScrolledClipView(clip)
            window.displayIfNeeded()
            CATransaction.flush()
            work.append(nowNanoseconds() - start)
            frame += 1
            return frame < 300 && self.withinBudget(since: scenarioStart, samples: work.count)
        }
        report.samples("rolagem contínua (trabalho por quadro)", work, extra: "quadros perdidos: \(missedFrames)")
    }

    /// Saltos para posições aleatórias, como ao arrastar a barra de rolagem.
    private func measureJumpScroll(_ editor: EditorUnderTest) async {
        let clip = editor.scrollView.contentView
        var random = SystemRandomNumberGenerator()
        var work: [UInt64] = []
        var frame = 0
        let scenarioStart = nowNanoseconds()
        await FrameDriver().run(on: editor.rootView) { [window, self] _ in
            let documentHeight = editor.scrollView.documentView?.frame.height ?? 0
            let target = Double.random(in: 0...max(0, documentHeight - clip.bounds.height), using: &random)
            let start = nowNanoseconds()
            clip.scroll(to: NSPoint(x: 0, y: target))
            editor.scrollView.reflectScrolledClipView(clip)
            window.displayIfNeeded()
            CATransaction.flush()
            work.append(nowNanoseconds() - start)
            frame += 1
            return frame < 100 && self.withinBudget(since: scenarioStart, samples: work.count)
        }
        report.samples("salto de rolagem para posição aleatória", work)
    }

    // MARK: Verificações automáticas

    /// Simula o que um método de entrada (por exemplo, japonês) faz: compõe
    /// texto marcado em etapas e depois confirma. Não substitui o teste manual.
    private func checkInputMethod(_ editor: EditorUnderTest, at caret: Int) {
        let client = editor.responder
        let none = NSRange(location: NSNotFound, length: 0)
        client.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        client.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        let markedWhileComposing = client.markedRange()
        let rect = client.firstRect(forCharacterRange: NSRange(location: caret, length: 1), actualRange: nil)
        client.insertText("日本", replacementRange: none)
        let committed = editor.text(utf16Range: NSRange(location: caret, length: 2))
        report.check("método de entrada: texto marcado durante a composição",
                     markedWhileComposing.location != NSNotFound && markedWhileComposing.length == 2,
                     "markedRange = \(markedWhileComposing)")
        report.check("método de entrada: confirmação insere o texto", committed == "日本", "texto = \(committed)")
        report.check("método de entrada: retângulo do candidato dentro da janela",
                     window.frame.insetBy(dx: -1, dy: -1).intersects(rect), "\(rect)")
        // Remove o texto do teste para não afetar as medições.
        client.insertText("", replacementRange: NSRange(location: caret, length: 2))
        editor.placeCaret(utf16Offset: caret)
    }

    private func checkAccessibility(_ editor: EditorUnderTest) {
        let element = editor.responder
        report.check("acessibilidade: papel de área de texto", element.accessibilityRole() == .textArea,
                     "\(element.accessibilityRole()?.rawValue ?? "nil")")
        report.check("acessibilidade: número de caracteres", element.accessibilityNumberOfCharacters() == editor.utf16Length)
        let insertionLine = element.accessibilityInsertionPointLineNumber()
        let lineRange = element.accessibilityRange(forLine: insertionLine)
        let selected = element.accessibilitySelectedTextRange()
        report.check("acessibilidade: linha do cursor contém o cursor",
                     NSLocationInRange(selected.location, lineRange) || selected.location == NSMaxRange(lineRange),
                     "linha \(insertionLine), intervalo \(lineRange), cursor \(selected.location)")
        let lineText = element.accessibilityString(for: lineRange) ?? ""
        report.check("acessibilidade: texto da linha do cursor", lineText == editor.text(utf16Range: lineRange),
                     "\(lineText.prefix(40).trimmingCharacters(in: .newlines))…")
        let start = nowNanoseconds()
        let value = element.accessibilityValue() as? String
        report.samples("acessibilidade: ler o valor completo (accessibilityValue)", [nowNanoseconds() - start],
                       extra: "\((value as NSString?)?.length ?? 0) unidades UTF-16")
    }
}
