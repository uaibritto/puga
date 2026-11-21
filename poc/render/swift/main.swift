// PoC-1 — Ponto de entrada.
//
// Uso:
//   OrkaRenderPoC --bench coretext|textkit2 1mib|100mib|longline
//   OrkaRenderPoC --interactive coretext|textkit2 1mib|100mib|longline
//
// O modo interativo abre o editor para o teste manual de método de entrada
// (japonês) e VoiceOver descrito no relatório.

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let arguments = CommandLine.arguments
    var window: NSWindow!
    var interactiveEditor: AnyObject?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard arguments.count == 4, let document = DocumentKind(rawValue: arguments[3]),
              ["coretext", "textkit2"].contains(arguments[2]) else {
            FileHandle.standardError.write("uso: --bench|--interactive coretext|textkit2 1mib|100mib|longline\n".data(using: .utf8)!)
            exit(2)
        }
        window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 1100, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
        )
        window.title = "Orka PoC-1 — \(arguments[2]) — \(document.label)"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        if arguments[1] == "--interactive" {
            let text = generateTestDocument(kind: document.testDocument)
            let editor: EditorUnderTest = arguments[2] == "coretext"
                ? CoreTextEditor(document: EditorDocument(text: text)) : TextKit2Editor(text: text)
            window.contentView = editor.rootView
            window.makeFirstResponder(editor.responder)
            interactiveEditor = editor
            listenForSnapshotRequests()
            return
        }

        let harness = Harness(window: window, editorKind: arguments[2], documentKind: document)
        Task { @MainActor in
            // Espera a janela aparecer de fato antes de medir.
            try? await Task.sleep(nanoseconds: 500_000_000)
            await harness.run()
            NSApp.terminate(nil)
        }
    }

    /// Validação externa (`poc/render/validation`): grava o conteúdo da janela
    /// num PNG quando recebe uma notificação distribuída com o caminho do arquivo.
    /// Renderiza só as views do app; janelas de outros processos (como a janela
    /// de candidatos do método de entrada) não aparecem.
    private func listenForSnapshotRequests() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.orka.poc.snapshot"), object: nil, queue: .main
        ) { [weak self] notification in
            guard let path = notification.object as? String else { return }
            MainActor.assumeIsolated { self?.writeSnapshot(to: path) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.orka.poc.dumpState"), object: nil, queue: .main
        ) { [weak self] notification in
            guard let path = notification.object as? String else { return }
            MainActor.assumeIsolated { self?.writeInputState(to: path) }
        }
        // Seleciona a fonte de entrada só no contexto de texto deste app
        // (NSTextInputContext). Não altera a fonte de entrada do sistema.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.orka.poc.selectInputSource"), object: nil, queue: .main
        ) { [weak self] notification in
            guard let identifier = notification.object as? String else { return }
            MainActor.assumeIsolated {
                (self?.interactiveEditor as? EditorUnderTest)?.responder.inputContext?.selectedKeyboardInputSource = identifier
            }
        }
    }

    /// Estado do protocolo NSTextInputClient, lido do próprio editor.
    private func writeInputState(to path: String) {
        guard let editor = interactiveEditor as? EditorUnderTest else { return }
        let client = editor.responder
        let selected = client.selectedRange()
        let marked = client.markedRange()
        var markedText = ""
        if marked.location != NSNotFound {
            // No Core Text o texto marcado fica fora do documento: lê do próprio editor.
            if let coreText = editor as? CoreTextEditor {
                markedText = coreText.editorView.markedTextForTesting ?? ""
            } else {
                markedText = client.attributedSubstring(forProposedRange: marked, actualRange: nil)?.string ?? ""
            }
        }
        let caretRect = client.firstRect(forCharacterRange: NSRange(location: selected.location, length: 0), actualRange: nil)
        let context = client.inputContext
        let state: [String: Any] = [
            "selectedLocation": selected.location, "selectedLength": selected.length,
            "markedLocation": marked.location == NSNotFound ? -1 : marked.location, "markedLength": marked.length,
            "markedText": markedText, "hasMarkedText": client.hasMarkedText(),
            "caretRect": [caretRect.origin.x, caretRect.origin.y, caretRect.width, caretRect.height],
            "windowFrame": [window.frame.origin.x, window.frame.origin.y, window.frame.width, window.frame.height],
            "selectedInputSource": context?.selectedKeyboardInputSource ?? "",
            "availableInputSources": context?.keyboardInputSources ?? [],
            "utf16Length": editor.utf16Length,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private func writeSnapshot(to path: String) {
        guard let view = window.contentView,
              let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: representation)
        try? representation.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
