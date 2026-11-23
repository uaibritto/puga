// Janela do documento: a superfície de texto Core Text própria (RENDERING.md) e a barra
// de estado com as informações do bloco 1. Bloco 3: edição com cursor, seleção, desfazer
// e refazer; salvar, "Salvar como…" e os avisos de alterações não salvas ao fechar e sair.

import AppKit

@MainActor
final class DocumentWindowController: NSWindowController, NSWindowDelegate {
    private var editorDocument: EditorDocument?

    let textView = TextScrollView(frame: .zero)
    private let infoLabel = NSTextField(labelWithString: "Nenhum arquivo aberto.")
    private let statusLabel = NSTextField(labelWithString: "")
    private let saveButton = NSButton(title: "Salvar", target: nil, action: nil)

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Orka"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 240)
        super.init(window: window)
        window.delegate = self
        buildContent()
        window.center()
        showWindow(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) não é usado")
    }

    var hasDocument: Bool { editorDocument != nil }

    /// Há alterações não salvas que o usuário ainda não decidiu descartar?
    var hasUnsavedChanges: Bool { !changesDiscarded && (editorDocument?.isModified ?? false) }
    private var changesDiscarded = false
    private var closingConfirmed = false
    /// Último alerta apresentado (para os testes).
    private(set) var lastAlert: NSAlert?

    // MARK: Ações

    @objc func openDocument(_ sender: Any?) {
        // Abrir outro arquivo nunca descarta alterações em silêncio.
        confirmUnsavedChanges { [weak self] proceed in
            if proceed { self?.presentOpenPanel() }
        }
    }

    private func presentOpenPanel() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.open(url: url) }
        }
    }

    func open(url: URL) {
        do {
            // Uma falha não altera o documento já aberto.
            let doc = try EditorDocument.open(url: url)
            editorDocument = doc
            changesDiscarded = false
            textView.show(doc)
            textView.viewport.onChange = { [weak self] in self?.documentChanged() }
            window?.makeFirstResponder(textView.viewport)
            display(doc.info)
            documentChanged()
            statusLabel.stringValue = "Aberto sem alterações."
        } catch {
            alert("Não foi possível abrir “\(url.lastPathComponent)”.", message(for: error))
        }
    }

    /// Indicador de modificado (ponto no botão de fechar) e situação.
    func documentChanged() {
        let modified = editorDocument?.isModified ?? false
        // Só quando muda: reatribuir a cada tecla faz o AppKit redesenhar o rótulo (R3).
        if window?.isDocumentEdited != modified { window?.isDocumentEdited = modified }
        let status = modified ? "Editado: alterações não salvas." : "Sem alterações desde o último salvamento."
        if statusLabel.stringValue != status { statusLabel.stringValue = status }
    }

    @objc func saveDocument(_ sender: Any?) {
        save(completion: nil)
    }

    /// Salva. `completion(true)` quando o conteúdo ficou gravado (também por "Salvar
    /// como…"). Se o arquivo mudou fora do Orka, nada é sobrescrito: oferece
    /// "Salvar como…" (decisão do fundador).
    func save(completion: ((Bool) -> Void)?) {
        guard let doc = editorDocument else { completion?(false); return }
        textView.viewport.commitComposition() // salvar confirma o texto marcado
        textView.viewport.endTyping() // o salvamento encerra o grupo de digitação
        do {
            report(try doc.save())
            completion?(true)
        } catch .externallyModified(let reason) {
            offerSaveAs(reason: reason, completion: completion)
        } catch {
            statusLabel.stringValue = "Não foi salvo. O arquivo em disco não foi alterado."
            alert("Não foi possível salvar.", message(for: error))
            completion?(false)
        }
    }

    private func report(_ durability: SaveDurability) {
        switch durability {
        case .complete:
            statusLabel.stringValue = "Salvo. Durabilidade completa."
        case .reduced(let note):
            statusLabel.stringValue = "Salvo com durabilidade reduzida."
            alert("Salvo com durabilidade reduzida.", note)
        case .noGuarantee(let note):
            statusLabel.stringValue = "Gravado, sem garantia de durabilidade."
            alert("Gravado, sem garantia de durabilidade.", note)
        }
        if let doc = editorDocument { display(doc.info) }
        window?.isDocumentEdited = editorDocument?.isModified ?? false
    }

    private func offerSaveAs(reason: String, completion: ((Bool) -> Void)?) {
        guard let window else { completion?(false); return }
        statusLabel.stringValue = "Não foi salvo: o arquivo foi alterado fora do Orka."
        let a = NSAlert()
        a.messageText = "O arquivo foi alterado fora do Orka."
        a.informativeText = "(\(reason).) Para não apagar essa alteração, o arquivo não será sobrescrito. Você pode salvar as suas alterações em outro arquivo."
        a.addButton(withTitle: "Salvar como…")
        a.addButton(withTitle: "Cancelar")
        lastAlert = a
        a.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { self?.presentSaveAsPanel(completion) } else { completion?(false) }
            }
        }
    }

    private func presentSaveAsPanel(_ completion: ((Bool) -> Void)?) {
        guard let window, let doc = editorDocument else { completion?(false); return }
        let current = URL(fileURLWithPath: doc.info.path)
        let panel = NSSavePanel()
        panel.directoryURL = current.deletingLastPathComponent()
        let base = current.deletingPathExtension().lastPathComponent, ext = current.pathExtension
        panel.nameFieldStringValue = ext.isEmpty ? "\(base) (cópia)" : "\(base) (cópia).\(ext)"
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url, let self else { completion?(false); return }
                self.saveAs(url: url, completion: completion)
            }
        }
    }

    /// Grava em `url` e passa a editar esse arquivo.
    func saveAs(url: URL, completion: ((Bool) -> Void)? = nil) {
        guard let doc = editorDocument else { completion?(false); return }
        textView.viewport.commitComposition()
        textView.viewport.endTyping()
        do {
            report(try doc.saveAs(url: url))
            completion?(true)
        } catch {
            statusLabel.stringValue = "Não foi salvo."
            alert("Não foi possível salvar como “\(url.lastPathComponent)”.", message(for: error))
            completion?(false)
        }
    }

    /// Antes de descartar o documento (fechar, abrir outro, sair): se há alterações
    /// não salvas, pergunta. `proceed(true)` só se foi salvo ou o usuário escolheu
    /// descartar.
    func confirmUnsavedChanges(_ proceed: @escaping (Bool) -> Void) {
        guard hasUnsavedChanges, let window, let doc = editorDocument else { proceed(true); return }
        let a = NSAlert()
        a.messageText = "Salvar as alterações em “\(doc.info.name)”?"
        a.informativeText = "Se você não salvar, as alterações serão perdidas."
        a.addButton(withTitle: "Salvar")
        a.addButton(withTitle: "Não salvar")
        a.addButton(withTitle: "Cancelar")
        lastAlert = a
        a.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                switch response {
                case .alertFirstButtonReturn:
                    self?.save { ok in proceed(ok) }
                case .alertSecondButtonReturn:
                    self?.changesDiscarded = true
                    proceed(true)
                default:
                    proceed(false)
                }
            }
        }
    }

    // MARK: Interface

    private func buildContent() {
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.textColor = .secondaryLabelColor
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let openButton = NSButton(title: "Abrir…", target: self, action: #selector(openDocument(_:)))
        saveButton.target = self
        saveButton.action = #selector(saveDocument(_:))
        saveButton.isEnabled = false
        for b in [openButton, saveButton] {
            b.controlSize = .small
            b.bezelStyle = .push
        }

        let bar = NSStackView(views: [infoLabel, statusLabel, openButton, saveButton])
        bar.orientation = .horizontal
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        bar.setHuggingPriority(.defaultHigh, for: .vertical)

        let content = NSView()
        for v in [textView, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            textView.topAnchor.constraint(equalTo: content.topAnchor),
            textView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window?.contentView = content
    }

    private func display(_ info: DocumentInfo) {
        saveButton.isEnabled = true
        window?.title = info.name
        window?.representedURL = URL(fileURLWithPath: info.path)
        let size = ByteCountFormatter.string(fromByteCount: Int64(info.sizeBytes), countStyle: .file)
        infoLabel.stringValue = "\(size) (\(info.sizeBytes) bytes) · \(info.lines) linhas · \(info.encoding) · fins de linha: \(info.lineEndings)"
        infoLabel.toolTip = info.path
    }

    private func alert(_ title: String, _ text: String) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.beginSheetModal(for: window)
    }

    private func message(for error: Error) -> String {
        switch error {
        case let e as DocumentOpenError:
            switch e {
            case .notFound: return "O arquivo não existe."
            case .permissionDenied: return "Sem permissão para ler o arquivo."
            case .isDirectory: return "É uma pasta, não um arquivo."
            case .notRegularFile: return "Não é um arquivo comum."
            case .invalidUTF8(let offset): return "O arquivo não é UTF-8 válido (byte \(offset)). O Orka abre só UTF-8 e não converte codificações."
            case .unsupportedEncoding(let enc): return "Codificação \(enc) não suportada. O Orka abre só UTF-8 e não converte codificações."
            case .io(let m): return m
            }
        case let e as DocumentSaveError:
            switch e {
            case .externallyModified(let reason):
                return "O arquivo foi alterado fora do Orka (\(reason)). Para não apagar essa alteração, nada foi gravado."
            case .permissionDenied(let step): return "Sem permissão (etapa: \(step)). O arquivo em disco não foi alterado."
            case .io(let step, let m): return "Falha na etapa de \(step): \(m). O arquivo em disco não foi alterado."
            }
        default:
            return String(describing: error)
        }
    }
}

extension DocumentWindowController {
    /// Fechar a janela nunca descarta alterações em silêncio.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        textView.viewport.commitComposition() // o texto marcado conta como alteração
        if closingConfirmed || !hasUnsavedChanges { return true }
        confirmUnsavedChanges { [weak self] proceed in
            guard proceed, let self else { return }
            self.closingConfirmed = true
            self.window?.close()
        }
        return false
    }
}

extension DocumentWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(saveDocument(_:)) ? hasDocument : true
    }
}
