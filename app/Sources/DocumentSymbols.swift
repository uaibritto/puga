// Símbolos do documento (bloco 7): Editar > Símbolos do documento… (⌃6).
//
// - Pede os símbolos ao núcleo pela fila do destaque (nada por tecla: só quando a
//   lista é pedida) e mostra um menu nativo, como os "itens do documento" do Xcode:
//   recuo por nível, ícone do sistema por tipo, seleção por digitação do próprio menu.
// - Escolher um item leva o cursor ao nome do símbolo e mostra a linha.
// - Fora do modo completo do destaque (arquivo grande, texto não reconhecido) o menu
//   explica que a lista está indisponível: nunca uma lista parcial como se fosse a
//   completa. Arquivos sem destaque (não `.rs`): o item fica desabilitado.

import AppKit

extension DocumentWindowController {
    /// Menu de símbolos (testes: o menu montado, sem abrir na tela).
    struct SymbolsMenu {
        let menu: NSMenu
        /// Item do símbolo que contém o cursor (o menu abre posicionado nele).
        let current: NSMenuItem?
    }

    @objc func showDocumentSymbols(_ sender: Any?) {
        guard let doc = editorDocument, let syntax = textView.viewport.syntax else {
            NSSound.beep()
            return
        }
        syntax.requestSymbols { [weak self] answer in
            MainActor.assumeIsolated {
                guard let self, self.editorDocument === doc else { return }
                let built = self.buildSymbolsMenu(answer, document: doc)
                self.presentSymbolsMenu(built)
            }
        }
    }

    /// Monta o menu a partir da resposta do núcleo.
    func buildSymbolsMenu(_ answer: SyntaxHighlighting.SymbolsAnswer, document doc: EditorDocument) -> SymbolsMenu {
        let menu = NSMenu(title: "Símbolos do documento")
        menu.autoenablesItems = false
        switch answer {
        case .unavailable(let reason):
            menu.addItem(Self.messageItem(reason))
            return SymbolsMenu(menu: menu, current: nil)
        case .symbols(let list) where list.isEmpty:
            menu.addItem(Self.messageItem("Nenhum símbolo neste arquivo."))
            return SymbolsMenu(menu: menu, current: nil)
        case .symbols(let list):
            let caret = doc.selection.head
            var current: NSMenuItem?
            for s in list {
                let item = NSMenuItem(title: s.label, action: #selector(goToSymbol(_:)), keyEquivalent: "")
                item.target = self
                item.indentationLevel = min(s.depth, 15) // limite do AppKit
                item.image = Self.icon(s.kind)
                item.representedObject = SymbolTarget(symbol: s, revision: doc.revision)
                item.setAccessibilityLabel("\(s.kind.name) \(s.label)")
                item.toolTip = "\(s.kind.name.capitalized), linha \(s.line + 1)"
                menu.addItem(item)
                // O mais interno que contém o cursor (a lista está em ordem do arquivo).
                if s.range.contains(caret) || s.range.upperBound == caret { current = item }
            }
            return SymbolsMenu(menu: menu, current: current)
        }
    }

    private static func messageItem(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// Ícone do sistema por tipo (decorativo: o tipo também está no rótulo de
    /// acessibilidade de cada item).
    private static func icon(_ kind: DocumentSymbolKind) -> NSImage? {
        if let cached = iconCache[kind] { return cached }
        let name = switch kind {
        case .function: "f.square"
        case .method: "m.square"
        case .structure: "s.square"
        case .enumeration: "e.square"
        case .union: "u.square"
        case .typeAlias: "t.square"
        case .trait: "t.circle"
        case .module: "shippingbox"
        case .macro: "number.square"
        case .implementation: "curlybraces.square"
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: kind.name)
        image?.isTemplate = true
        iconCache[kind] = image
        return image
    }

    @MainActor private static var iconCache: [DocumentSymbolKind: NSImage] = [:]

    /// Abre o menu junto da linha do cursor, posicionado no símbolo atual.
    private func presentSymbolsMenu(_ built: SymbolsMenu) {
        if let present = symbolsMenuPresenter {
            present(built)
            return
        }
        let vp = textView.viewport
        guard let doc = editorDocument else { return }
        let line = doc.line(ofByte: doc.selection.head)
        let y = min(max(0, CGFloat(line) * vp.lineHeight - vp.frame.minY), vp.bounds.height - vp.lineHeight)
        built.menu.popUp(positioning: built.current, at: NSPoint(x: vp.gutterWidth, y: y), in: vp)
    }

    /// Leva o cursor ao nome do símbolo escolhido e mostra a linha.
    @objc func goToSymbol(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SymbolTarget, let doc = editorDocument else { return }
        // O menu é modal: o texto não muda enquanto ele está aberto. Mesmo assim, uma
        // posição de outra revisão nunca é usada.
        guard target.revision == doc.revision else {
            NSSound.beep()
            return
        }
        let at = target.symbol.nameRange.lowerBound
        goTo(line: doc.line(ofByte: at) + 1)
        textView.viewport.applySelection(.caret(at))
        textView.viewport.scrollCaretToVisible()
    }
}

/// Símbolo escolhido e a revisão do documento em que a posição vale.
final class SymbolTarget: NSObject {
    let symbol: DocumentSymbol
    let revision: Int
    init(symbol: DocumentSymbol, revision: Int) {
        self.symbol = symbol
        self.revision = revision
    }
}
