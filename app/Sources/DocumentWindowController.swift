// Janela do documento: a superfície de texto Core Text própria (RENDERING.md) e a barra
// de estado com as informações do bloco 1. Bloco 3: edição com cursor, seleção, desfazer
// e refazer; salvar, "Salvar como…" e os avisos de alterações não salvas ao fechar e sair.
// Bloco 4, D1: um documento por janela (o registro fica em AppDelegate.swift), documento
// novo sem arquivo, abas nativas e arquivos arrastados para a janela.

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
        // Abas nativas: as janelas de documento do Orka se agrupam entre si (a
        // preferência do sistema decide se novas janelas abrem como abas).
        window.tabbingIdentifier = "dev.orka.document"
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

    /// Chamado quando a janela fecha (o registro de documentos a esquece).
    var onClose: (() -> Void)?
    /// Chamado depois de um "Salvar como…" bem-sucedido (arquivos recentes).
    var onSavedAs: ((URL) -> Void)?
    /// Nome do documento sem arquivo ("Sem título", "Sem título 2"…).
    private(set) var untitledName: String?

    /// Número de "Sem título N" (1 para "Sem título"), enquanto não tem arquivo.
    var untitledNumber: Int? {
        guard let name = untitledName, editorDocument?.isUntitled == true else { return nil }
        return name == "Sem título" ? 1 : Int(name.dropFirst("Sem título ".count))
    }

    /// Caminho real do arquivo aberto (nil sem documento ou sem arquivo).
    var filePath: String? {
        guard let doc = editorDocument, !doc.isUntitled else { return nil }
        return doc.info.path
    }

    /// Documento sem arquivo, vazio e nunca editado: pode ser substituído ao abrir.
    var isPristine: Bool {
        guard let doc = editorDocument else { return true }
        return doc.isUntitled && !doc.isModified && !doc.canUndo && doc.byteLength == 0
    }

    /// Há alterações não salvas que o usuário ainda não decidiu descartar?
    var hasUnsavedChanges: Bool { !changesDiscarded && (editorDocument?.isModified ?? false) }
    private var changesDiscarded = false
    private var closingConfirmed = false
    /// Último alerta apresentado (para os testes).
    private(set) var lastAlert: NSAlert?

    // MARK: Ações

    /// Abre `url` nesta janela (testes e reaproveitamento). Nunca substitui um
    /// documento com alterações não salvas.
    @discardableResult
    func open(url: URL) -> Bool {
        guard !hasUnsavedChanges else { return false }
        do {
            // Uma falha não altera o documento já aberto.
            load(try EditorDocument.open(url: url))
            return true
        } catch {
            alert("Não foi possível abrir “\(url.lastPathComponent)”.", Self.message(for: error))
            return false
        }
    }

    /// Passa a mostrar e editar `doc`.
    func load(_ doc: EditorDocument) {
        editorDocument = doc
        changesDiscarded = false
        closingConfirmed = false
        untitledName = nil
        textView.show(doc)
        textView.viewport.onChange = { [weak self] in self?.documentChanged() }
        window?.makeFirstResponder(textView.viewport)
        display(doc.info)
        documentChanged()
        statusLabel.stringValue = "Aberto sem alterações."
    }

    /// Documento novo, vazio, sem arquivo.
    func loadUntitled(name: String) {
        let doc = EditorDocument.newUntitled()
        load(doc)
        untitledName = name
        display(doc.info)
        statusLabel.stringValue = "Documento novo: salvar pede um nome e uma pasta."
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
        // Documento novo: salvar é "Salvar como…" (escolher nome e pasta).
        if doc.isUntitled { presentSaveAsPanel(completion); return }
        do {
            report(try doc.save())
            completion?(true)
        } catch .externallyModified(let reason) {
            offerSaveAs(reason: reason, completion: completion)
        } catch .untitled {
            presentSaveAsPanel(completion)
        } catch {
            statusLabel.stringValue = "Não foi salvo. O arquivo em disco não foi alterado."
            alert("Não foi possível salvar.", Self.message(for: error))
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

    /// "Salvar como…" (⇧⌘S).
    @objc func saveDocumentAs(_ sender: Any?) {
        textView.viewport.commitComposition()
        presentSaveAsPanel(nil)
    }

    private func presentSaveAsPanel(_ completion: ((Bool) -> Void)?) {
        guard let window, let doc = editorDocument else { completion?(false); return }
        let panel = NSSavePanel()
        if doc.isUntitled {
            // Documento novo: pasta padrão do painel, nome da janela.
            panel.nameFieldStringValue = "\(untitledName ?? "Sem título").txt"
        } else {
            let current = URL(fileURLWithPath: doc.info.path)
            panel.directoryURL = current.deletingLastPathComponent()
            let base = current.deletingPathExtension().lastPathComponent, ext = current.pathExtension
            panel.nameFieldStringValue = ext.isEmpty ? "\(base) (cópia)" : "\(base) (cópia).\(ext)"
        }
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
            untitledName = nil
            onSavedAs?(URL(fileURLWithPath: doc.info.path))
            completion?(true)
        } catch {
            statusLabel.stringValue = "Não foi salvo."
            alert("Não foi possível salvar como “\(url.lastPathComponent)”.", Self.message(for: error))
            completion?(false)
        }
    }

    /// Antes de descartar o documento (fechar, abrir outro, sair): se há alterações
    /// não salvas, pergunta. `proceed(true)` só se foi salvo ou o usuário escolheu
    /// descartar.
    func confirmUnsavedChanges(_ proceed: @escaping (Bool) -> Void) {
        guard hasUnsavedChanges, let window, let doc = editorDocument else { proceed(true); return }
        let a = NSAlert()
        a.messageText = "Salvar as alterações em “\(untitledName ?? doc.info.name)”?"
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

        // Abrir é do aplicativo (abre numa janela própria): alvo pela cadeia de respostas.
        let openButton = NSButton(title: "Abrir…", target: nil, action: #selector(AppDelegate.openDocumentWindow(_:)))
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
        // Arquivos arrastados para a janela abrem em janelas (ou abas) próprias.
        textView.registerForDraggedTypes([.fileURL])
    }

    private func display(_ info: DocumentInfo) {
        saveButton.isEnabled = true
        if editorDocument?.isUntitled == true {
            window?.title = untitledName ?? "Sem título"
            window?.representedURL = nil
            infoLabel.stringValue = "Documento novo, ainda sem arquivo."
            infoLabel.toolTip = nil
            return
        }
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

    static func message(for error: Error) -> String {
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
            case .untitled:
                return "O documento ainda não tem arquivo: use “Salvar como…”."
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

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    /// Botão "+" da barra de abas nativa: documento novo como aba desta janela.
    @objc override func newWindowForTab(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.newTab(in: self)
    }
}

extension DocumentWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)): hasDocument
        default: true
        }
    }
}

// MARK: - Arquivos arrastados para a janela

extension TextScrollView {
    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    @objc override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(sender).isEmpty ? [] : .copy
    }

    @objc override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard !urls.isEmpty, let app = NSApp.delegate as? AppDelegate else { return false }
        app.open(urls)
        return true
    }
}
