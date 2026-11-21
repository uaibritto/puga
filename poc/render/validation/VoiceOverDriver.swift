// PoC-1 — Roteiro de VoiceOver real.
//
// Ferramenta de teste descartável. Pressupõe o VoiceOver já ligado pelo
// usuário (o roteiro não liga nem configura o VoiceOver).
//
// Abre o app da PoC, envia teclas pelo caminho de hardware (HID), que é o que
// o VoiceOver intercepta, e depois de cada passo lê o painel de legendas do
// VoiceOver (o texto falado) pela API de acessibilidade, sem capturar a tela.
// Ainda não validado com o VoiceOver ligado (ver poc-1-rendering.md, seção 7).
// Só envia teclas se o app sob teste estiver em primeiro plano, para nunca
// digitar em outro aplicativo.
//
// Uso: VoiceOverDriver <app> <coretext|textkit2> <pasta de evidências>

import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 4 else { print("uso: VoiceOverDriver <app> <coretext|textkit2> <pasta>"); exit(2) }
let editorKind = arguments[2]
let evidence = URL(fileURLWithPath: arguments[3])
try? FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)

func settle(_ seconds: Double) { CFRunLoopRunInMode(.defaultMode, seconds, false) }

let process = Process()
process.executableURL = URL(fileURLWithPath: arguments[1])
process.arguments = ["--interactive", editorKind, "1mib"]
try process.run()
let pid = process.processIdentifier
settle(2.0)
NSRunningApplication(processIdentifier: pid)?.activate()
settle(3.0)

let source = CGEventSource(stateID: .hidSystemState)

func key(_ code: CGKeyCode, _ characters: String? = nil, flags: CGEventFlags = []) -> Bool {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return false }
        event.flags = flags
        if let characters {
            let utf16 = Array(characters.utf16)
            event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        }
        event.post(tap: .cghidEventTap)
        settle(0.05)
    }
    return true
}

/// Lê os textos que o próprio processo do VoiceOver expõe pela acessibilidade
/// (painel de legendas). Não captura a tela: uma captura de tela inteira pega
/// conteúdo de outros apps do usuário e dispara pedidos de permissão do sistema.
func captionTexts() -> [String] {
    guard let voiceOver = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.VoiceOver").first else {
        return ["(VoiceOver não está rodando)"]
    }
    let application = AXUIElementCreateApplication(voiceOver.processIdentifier)
    var texts: [String] = []
    func visit(_ element: AXUIElement, depth: Int) {
        guard depth < 8 else { return }
        for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
               let text = value as? String, !text.isEmpty { texts.append(text) }
        }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        for child in (children as? [AXUIElement]) ?? [] { visit(child, depth: depth + 1) }
    }
    var windows: CFTypeRef?
    AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows)
    for window in (windows as? [AXUIElement]) ?? [] { visit(window, depth: 0) }
    return texts.isEmpty ? ["(nenhum texto exposto pelo VoiceOver)"] : texts
}

func capture(_ step: String) {
    let texts = captionTexts()
    print("| \(editorKind) | \(step) | \(texts.joined(separator: " / ").replacingOccurrences(of: "|", with: "\\|")) |")
}

let arrows: CGEventFlags = [.maskNumericPad, .maskSecondaryFn]
let voiceOverModifier: CGEventFlags = [.maskControl, .maskAlternate]

capture("01-foco-inicial")
let steps: [(String, () -> Bool)] = [
    ("02-seta-baixo", { key(125, flags: arrows) }),
    ("03-seta-baixo", { key(125, flags: arrows) }),
    ("04-seta-direita", { key(124, flags: arrows) }),
    ("05-digitar-x", { key(7, "x") }),
    ("06-shift-direita", { key(124, flags: arrows.union(.maskShift)) }),
    ("07-vo-ler-linha", { key(37, flags: voiceOverModifier) }),          // VO+L: ler a linha
    ("08-vo-descrever", { key(99, flags: voiceOverModifier.union(.maskSecondaryFn)) }), // VO+F3: descrever o item
]
for (name, action) in steps {
    guard action() else {
        print("passo \(name): app não estava em primeiro plano; nada foi enviado")
        break
    }
    settle(2.2)
    capture(name)
}
process.terminate()
process.waitUntilExit()
