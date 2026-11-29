// Janela do documento: a superfície de texto Core Text própria (RENDERING.md) e a barra
// de estado com as informações do bloco 1. Bloco 3: edição com cursor, seleção, desfazer
// e refazer; salvar, "Salvar como…" e os avisos de alterações não salvas ao fechar e sair.
// Bloco 4, D1: um documento por janela (o registro fica em AppDelegate.swift), documento
// novo sem arquivo, abas nativas e arquivos arrastados para a janela.
// Bloco 4, D2: cópia de recuperação (Recovery.swift), restauração com a faixa "Recuperado
// após falha", e alteração externa (FileWatcher.swift): recarrega sozinho sem edições
// locais; com edições, oferece "Recarregar" e "Manter minha versão".

import AppKit

@MainActor
final class DocumentWindowController: NSWindowController, NSWindowDelegate {
    private(set) var editorDocument: EditorDocument?

    let textView = TextScrollView(frame: .zero)
    private let infoLabel = NSTextField(labelWithString: "Nenhum arquivo aberto.")
    private let statusLabel = NSTextField(labelWithString: "")
    /// Linha, coluna e tamanho da seleção (D4).
    let positionLabel = NSTextField(labelWithString: "")
    /// Apresenta o menu de símbolos (bloco 7; testes: recebe o menu em vez de abrir).
    var symbolsMenuPresenter: ((SymbolsMenu) -> Void)?
    /// Aviso de destaque de sintaxe degradado (bloco 6; ADR 0004, §3). Vazio e
    /// escondido quando o destaque está completo ou não existe.
    let syntaxLabel = NSTextField(labelWithString: "")
    private var pendingPosition: DispatchWorkItem?
    private let saveButton = NSButton(title: "Salvar", target: nil, action: nil)
    /// Faixa de aviso (recuperado, alterado ou apagado fora do Puga).
    let noticeBar = NoticeBar()

    /// Aviso mostrado na faixa.
    enum Notice: Equatable {
        case recovered(originalChanged: Bool)
        case externallyModified(reason: String)
        case missing
    }
    private(set) var notice: Notice?
    /// Recarregamentos automáticos por alteração externa (testes).
    private(set) var reloadCount = 0

    /// Cópia de recuperação deste documento (D2).
    var recovery: RecoveryTracker? {
        didSet {
            recovery?.snapshot = { [weak self] in
                guard let self, let doc = self.editorDocument, self.hasUnsavedChanges else { return nil }
                return (doc.recoverySnapshot(), self.untitledName ?? "")
            }
            recovery?.onStateChange = { [weak self] in self?.refreshStatus() }
        }
    }
    private var watcher: FileWatcher?
    /// Busca e substituição (D3), criada no primeiro uso.
    private(set) var searchController: SearchController?
    var search: SearchController {
        if let s = searchController { return s }
        let s = SearchController(viewport: textView.viewport, host: findHost, collapsed: findCollapsed)
        searchController = s
        return s
    }

    /// Projeto desta janela-aba (bloco 8, P5); nil para documentos fora de projeto, que
    /// se comportam como antes.
    let project: ProjectController?
    /// Barra lateral do projeto (uma por janela-aba, D1).
    private(set) var sidebar: ProjectSidebarController?
    /// Painel da abertura rápida (ADR 0007, Q9), criado na primeira vez.
    var quickOpen: QuickOpenController?

    init(project: ProjectController? = nil) {
        self.project = project
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Puga"
        window.isReleasedWhenClosed = false
        // Abas nativas: as janelas de documento do Puga se agrupam entre si (a
        // preferência do sistema decide se novas janelas abrem como abas).
        // Projeto: as abas dele se agrupam só entre si (D1, critério 8).
        window.tabbingIdentifier = project?.tabbingIdentifier ?? "dev.orka.document"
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
    func load(_ doc: EditorDocument, notice: Notice? = nil) {
        editorDocument = doc
        changesDiscarded = false
        closingConfirmed = false
        untitledName = nil
        textView.show(doc)
        configureSyntax()
        textView.viewport.onChange = { [weak self] in self?.documentChanged() }
        textView.viewport.onSelectionChange = { [weak self] in self?.schedulePositionUpdate() }
        window?.makeFirstResponder(textView.viewport)
        display(doc.info)
        show(notice)
        restartWatcher()
        searchController?.documentReplaced()
        documentChanged()
        if !doc.isModified { statusLabel.stringValue = "Aberto sem alterações." }
    }

    /// Liga o destaque de sintaxe pelo nome do arquivo (bloco 6) e mostra o aviso
    /// quando o destaque está degradado.
    private func configureSyntax() {
        guard let doc = editorDocument else { return }
        let viewport = textView.viewport
        let name = doc.isUntitled ? "" : doc.info.name
        if viewport.syntax == nil || viewport.syntaxFileName != name {
            viewport.syntaxFileName = name
            viewport.configureSyntax(fileName: name)
        }
        viewport.syntax?.onModeChange = { [weak self] in self?.refreshSyntaxNotice() }
        refreshSyntaxNotice()
    }

    func refreshSyntaxNotice() {
        let text = textView.viewport.syntax?.degradedNotice ?? ""
        if syntaxLabel.stringValue != text { syntaxLabel.stringValue = text }
        syntaxLabel.isHidden = text.isEmpty
    }

    /// Documento restaurado de uma cópia de recuperação (D2): continua não salvo, com a
    /// faixa "Recuperado após falha".
    func loadRecovered(_ r: RecoveredDocument) {
        load(r.document, notice: .recovered(originalChanged: r.originalChanged))
        if r.isUntitled {
            untitledName = r.label.isEmpty ? "Sem título" : r.label
            display(r.document.info)
        }
        statusLabel.stringValue = "Recuperado após falha: alterações não salvas."
    }

    /// Documento novo, vazio, sem arquivo.
    func loadUntitled(name: String) {
        let doc = EditorDocument.newUntitled()
        load(doc)
        untitledName = name
        display(doc.info)
        statusLabel.stringValue = "Documento novo: salvar pede um nome e uma pasta."
    }

    /// Indicador de modificado (ponto no botão de fechar) e situação; agenda ou apaga a
    /// cópia de recuperação.
    func documentChanged() {
        recovery?.documentChanged(modified: hasUnsavedChanges)
        searchController?.documentEdited()
        refreshStatus()
        schedulePositionUpdate()
    }

    private func refreshStatus() {
        let modified = editorDocument?.isModified ?? false
        // Só quando muda: reatribuir a cada tecla faz o AppKit redesenhar o rótulo (R3).
        if window?.isDocumentEdited != modified { window?.isDocumentEdited = modified }
        var status = modified ? "Editado: alterações não salvas." : "Sem alterações desde o último salvamento."
        if modified, let e = recovery?.lastError {
            status += " Atenção: a cópia de recuperação não foi gravada (\(RecoveryStore.describe(e)))."
        }
        if statusLabel.stringValue != status { statusLabel.stringValue = status }
    }

    @objc func saveDocument(_ sender: Any?) {
        save(completion: nil)
    }

    /// Salva. `completion(true)` quando o conteúdo ficou gravado (também por "Salvar
    /// como…"). Se o arquivo mudou fora do Puga, nada é sobrescrito: oferece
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
        // Salvo: a cópia de recuperação não é mais necessária.
        recovery?.documentChanged(modified: hasUnsavedChanges)
        if case .recovered = notice, !hasUnsavedChanges { show(nil) }
    }

    private func offerSaveAs(reason: String, completion: ((Bool) -> Void)?) {
        guard let window else { completion?(false); return }
        statusLabel.stringValue = "Não foi salvo: o arquivo foi alterado fora do Puga."
        let a = NSAlert()
        a.messageText = "O arquivo foi alterado fora do Puga."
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
            // Outra extensão: liga ou desliga o destaque.
            configureSyntax()
            if notice != nil { show(nil) }
            restartWatcher()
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
                    self?.recovery?.discard() // descartado: a cópia de recuperação também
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

        positionLabel.textColor = .secondaryLabelColor
        positionLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        positionLabel.setAccessibilityLabel("Posição do cursor")
        syntaxLabel.textColor = .secondaryLabelColor
        syntaxLabel.lineBreakMode = .byTruncatingTail
        syntaxLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        syntaxLabel.isHidden = true
        let bar = NSStackView(views: [infoLabel, statusLabel, syntaxLabel, positionLabel, openButton, saveButton])
        bar.orientation = .horizontal
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        bar.setHuggingPriority(.defaultHigh, for: .vertical)

        let content = NSView()
        for v in [noticeBar, findHost, textView, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        // A faixa de aviso fica acima do texto; escondida, não ocupa espaço.
        noticeHeight = noticeBar.heightAnchor.constraint(equalToConstant: 0)
        noticeHeight?.isActive = true
        NSLayoutConstraint.activate([
            noticeBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            noticeBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            noticeBar.topAnchor.constraint(equalTo: content.topAnchor),
            textView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            findHost.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            findHost.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            findHost.topAnchor.constraint(equalTo: noticeBar.bottomAnchor),
            findCollapsed,
            textView.topAnchor.constraint(equalTo: findHost.bottomAnchor),
            textView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        if let project {
            installSidebar(project, editor: content)
        } else {
            window?.contentView = content
        }
        // Arquivos arrastados para a janela abrem em janelas (ou abas) próprias.
        textView.registerForDraggedTypes([.fileURL])
    }

    private var noticeHeight: NSLayoutConstraint?
    /// Espaço da barra de busca (D3), acima do texto; fechado enquanto ela não aparece.
    private let findHost = NSView()
    private lazy var findCollapsed = findHost.heightAnchor.constraint(equalToConstant: 0)

    /// Janela de projeto: barra lateral nativa ao lado do editor (`NSSplitViewController`).
    private func installSidebar(_ project: ProjectController, editor content: NSView) {
        guard let window else { return }
        let frame = window.frame
        let side = ProjectSidebarController(tree: project.tree)
        side.openFile = { [weak self] node in
            guard let self else { return }
            (NSApp.delegate as? AppDelegate)?.openFromProject(node, in: self)
        }
        sidebar = side
        let split = NSSplitViewController()
        let sideItem = NSSplitViewItem(sidebarWithViewController: side)
        sideItem.minimumThickness = 160
        sideItem.maximumThickness = 520
        sideItem.canCollapse = true
        let editor = NSViewController()
        editor.view = content
        split.addSplitViewItem(sideItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: editor))
        window.contentViewController = split
        window.setFrame(frame, display: false)
        split.splitView.setPosition(240, ofDividerAt: 0)
        window.title = project.tree.rootName
        infoLabel.stringValue = "Projeto: escolha um arquivo na barra lateral."
    }

    /// Título da janela de projeto sem documento, e subtítulo com o projeto.
    func refreshProjectTitle() {
        guard let project else { return }
        if editorDocument == nil { window?.title = project.tree.rootName }
        window?.subtitle = editorDocument == nil ? "" : project.tree.rootName
    }

    private func display(_ info: DocumentInfo) {
        saveButton.isEnabled = true
        defer { refreshProjectTitle() }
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
            case .invalidUTF8(let offset): return "O arquivo não é UTF-8 válido (byte \(offset)). O Puga abre só UTF-8 e não converte codificações."
            case .unsupportedEncoding(let enc): return "Codificação \(enc) não suportada. O Puga abre só UTF-8 e não converte codificações."
            case .io(let m): return m
            }
        case let e as DocumentSaveError:
            switch e {
            case .untitled:
                return "O documento ainda não tem arquivo: use “Salvar como…”."
            case .externallyModified(let reason):
                return "O arquivo foi alterado fora do Puga (\(reason)). Para não apagar essa alteração, nada foi gravado."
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
        sidebar?.detach()
        watcher?.stop()
        watcher = nil
        // A janela só fecha depois de salvar ou descartar (perguntado antes). Se ainda
        // houver alterações (fechamento sem pergunta, pelo próprio app), a cópia é
        // atualizada em vez de apagada: nunca se perde texto não salvo em silêncio.
        if hasUnsavedChanges { recovery?.flush() } else { recovery?.discard() }
        onClose?()
    }

    // MARK: Projeto (bloco 8, P5)

    @objc func closeProject(_ sender: Any?) {
        guard let project else { return }
        (NSApp.delegate as? AppDelegate)?.closeProject(project)
    }

    /// D4: "Mostrar itens ocultados pelo Puga" (por janela, sem persistir).
    @objc func toggleHiddenItems(_ sender: Any?) { sidebar?.toggleHiddenItems(sender) }

    @objc func refreshProjectFolder(_ sender: Any?) { sidebar?.refreshSelectedFolder(sender) }

    /// Componentes do arquivo aberto relativos à raiz do projeto (bytes), ou nil se ele
    /// está fora do projeto. O caminho do documento é o real; a raiz, o último conferido.
    var projectComponents: [Data]? {
        guard let project, let path = filePath else { return nil }
        var root = project.tree.session.rootPath
        if root.last != UInt8(ascii: "/") { root.append(UInt8(ascii: "/")) }
        let p = Data(path.utf8)
        guard p.count > root.count, p.starts(with: root) else { return nil }
        return p.dropFirst(root.count).split(separator: UInt8(ascii: "/")).map { Data($0) }
    }

    /// "Revelar na barra lateral" (⇧⌘J): mostra a barra lateral, expande o caminho e
    /// seleciona o arquivo atual.
    @objc func revealInProject(_ sender: Any?) {
        guard let sidebar, let components = projectComponents else { return }
        if let split = window?.contentViewController as? NSSplitViewController, let item = split.splitViewItems.first, item.isCollapsed {
            item.isCollapsed = false
        }
        sidebar.reveal(components) { [weak self] node in
            guard node != nil, let self else { return }
            self.window?.makeFirstResponder(sidebar.outline)
        }
    }

    /// "Abrir rapidamente…" (⇧⌘O, ADR 0007, Q9): painel ligado a esta janela de projeto.
    @objc func showQuickOpen(_ sender: Any?) {
        guard project != nil else { return }
        if quickOpen == nil { quickOpen = QuickOpenController(owner: self) }
        quickOpen?.show()
    }

    @objc func toggleSidebar(_ sender: Any?) {
        (window?.contentViewController as? NSSplitViewController)?.toggleSidebar(sender)
    }

    /// Botão "+" da barra de abas nativa: documento novo como aba desta janela.
    @objc override func newWindowForTab(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.newTab(in: self)
    }
}

extension DocumentWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)), #selector(showFindBar(_:)), #selector(showReplaceBar(_:)): hasDocument
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): hasDocument && !SearchController.lastOptions.text.isEmpty
        case #selector(useSelectionForFind(_:)): hasDocument && editorDocument?.selection.isEmpty == false
        case #selector(goToLine(_:)): hasDocument
        // Bloco 7: só com destaque de sintaxe (arquivos .rs).
        case #selector(showDocumentSymbols(_:)): hasDocument && textView.viewport.syntax != nil
        // Bloco 8, P5: projeto.
        case #selector(closeProject(_:)): project != nil
        case #selector(showQuickOpen(_:)): project?.tree.isOpen == true
        case #selector(toggleHiddenItems(_:)), #selector(refreshProjectFolder(_:)):
            sidebar?.validateMenuItem(item) ?? false
        case #selector(toggleSidebar(_:)): sidebar != nil
        case #selector(revealInProject(_:)): sidebar != nil && projectComponents != nil && project?.tree.isOpen == true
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

// MARK: - Recuperação e alteração externa (bloco 4, D2)

extension DocumentWindowController {
    /// Mostra (ou esconde, com nil) a faixa de aviso.
    func show(_ n: Notice?) {
        notice = n
        guard let n else {
            noticeBar.hide()
            noticeHeight?.isActive = true
            return
        }
        switch n {
        case .recovered(let originalChanged):
            var text = "Recuperado após falha: este texto não salvo foi restaurado da cópia de recuperação."
            if originalChanged { text += " O arquivo em disco mudou depois da cópia; para não sobrescrevê-lo, salvar vai pedir outro arquivo." }
            noticeBar.show(text, buttons: [("Manter", { [weak self] in self?.show(nil) }),
                                           ("Descartar", { [weak self] in self?.confirmDiscardRecovered() })])
        case .externallyModified(let reason):
            noticeBar.show("O arquivo foi alterado fora do Puga (\(reason)). As suas alterações não salvas continuam aqui.",
                           buttons: [("Recarregar", { [weak self] in self?.confirmReload() }),
                                     ("Manter minha versão", { [weak self] in self?.keepMyVersion() })])
        case .missing:
            noticeBar.show("O arquivo foi apagado ou movido fora do Puga. O texto continua aberto aqui.",
                           buttons: [("Salvar como…", { [weak self] in self?.saveDocumentAs(nil) }),
                                     ("Ignorar", { [weak self] in self?.show(nil) })])
        }
        noticeHeight?.isActive = false
    }

    /// Observa o arquivo do documento (nenhum para documento sem arquivo).
    func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let path = filePath else { return }
        let w = FileWatcher(path: path)
        w.onChange = { [weak self] in self?.checkDisk() }
        w.start()
        watcher = w
    }

    /// Compara o arquivo em disco com o que o Puga conhece e reage: sem edições locais,
    /// recarrega; com edições, avisa e pergunta. Nunca grava nada.
    func checkDisk() {
        guard let doc = editorDocument, !doc.isUntitled else { return }
        watcher?.rearmIfNeeded()
        switch doc.diskState {
        case .unchanged:
            if notice == .missing { show(nil) }
            if case .externallyModified = notice { show(nil) }
        case .modified(let reason):
            // Recuperado com o arquivo já mudado: a faixa de recuperado já diz isso.
            if notice == .recovered(originalChanged: true) { return }
            if hasUnsavedChanges || textView.viewport.hasMarkedText() {
                // Também substitui a faixa de recuperado: o texto continua aqui, não salvo.
                show(.externallyModified(reason: reason))
            } else {
                reloadFromDisk()
            }
        case .missing:
            show(.missing)
        case .unreadable:
            break // sem como concluir agora; o próximo evento tenta de novo
        }
    }

    /// Relê o arquivo do disco nesta janela, mantendo cursor e rolagem o mais perto
    /// possível (mesma linha e coluna, limitadas ao texto novo).
    func reloadFromDisk() {
        guard let doc = editorDocument, let path = filePath else { return }
        let viewport = textView.viewport
        viewport.commitComposition()
        let sel = doc.selection
        let place = { (b: Int) -> (Int, Int) in let l = doc.line(ofByte: b); return (l, b - doc.lineStartByte(l)) }
        let (anchor, head) = (place(sel.anchor), place(sel.head))
        let origin = textView.contentView.bounds.origin
        let fresh: EditorDocument
        do {
            fresh = try EditorDocument.open(url: URL(fileURLWithPath: path))
        } catch {
            statusLabel.stringValue = "O arquivo mudou fora do Puga, mas não foi possível relê-lo: \(Self.message(for: error))"
            return
        }
        recovery?.discard()
        load(fresh)
        let clamp = { (p: (Int, Int)) -> Int in
            let line = max(0, min(p.0, fresh.lineCount - 1))
            let b = fresh.lineStartByte(line) + min(p.1, fresh.lineContentLength(line))
            return fresh.byte(ofUTF16: fresh.utf16(ofByte: b)) // limite de caractere
        }
        fresh.setSelection(TextSelection(anchor: clamp(anchor), head: clamp(head)))
        let clip = textView.contentView
        let maxY = max(0, (textView.documentView?.frame.height ?? 0) - clip.bounds.height)
        let maxX = max(0, (textView.documentView?.frame.width ?? 0) - clip.bounds.width)
        clip.scroll(to: NSPoint(x: min(origin.x, maxX), y: min(origin.y, maxY)))
        textView.reflectScrolledClipView(clip)
        viewport.needsDisplay = true
        reloadCount += 1
        statusLabel.stringValue = "Recarregado: o arquivo foi alterado fora do Puga."
    }

    private func confirmReload() {
        guard let window, let doc = editorDocument else { return }
        let a = NSAlert()
        a.messageText = "Recarregar “\(doc.info.name)” do disco?"
        a.informativeText = "As alterações não salvas neste documento serão descartadas e substituídas pela versão do disco."
        a.addButton(withTitle: "Recarregar")
        a.addButton(withTitle: "Cancelar")
        lastAlert = a
        a.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { self?.reloadFromDisk() }
            }
        }
    }

    private func keepMyVersion() {
        guard let doc = editorDocument else { return }
        do {
            try doc.adoptDiskVersion()
            show(nil)
            statusLabel.stringValue = "Mantida a sua versão: salvar vai gravar por cima da alteração feita fora do Puga."
        } catch {
            show(nil)
            alert("A sua versão continua aqui, mas a versão do disco não pôde ser lida.",
                  "\(Self.message(for: error)) Para não sobrescrever o arquivo, salvar vai oferecer “Salvar como…”.")
        }
    }

    private func confirmDiscardRecovered() {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = "Descartar o texto recuperado?"
        a.informativeText = filePath == nil
            ? "O texto recuperado será apagado e a janela será fechada. Isso não pode ser desfeito."
            : "O texto recuperado será apagado e a janela voltará a mostrar o arquivo como está no disco. Isso não pode ser desfeito."
        a.addButton(withTitle: "Descartar")
        a.addButton(withTitle: "Cancelar")
        lastAlert = a
        a.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { self?.discardRecovered() }
            }
        }
    }

    /// Descarta o texto recuperado (escolha explícita, já confirmada).
    func discardRecovered() {
        recovery?.discard()
        if let path = filePath, let doc = try? EditorDocument.open(url: URL(fileURLWithPath: path)) {
            load(doc)
            statusLabel.stringValue = "Texto recuperado descartado."
            return
        }
        changesDiscarded = true
        closingConfirmed = true
        show(nil)
        window?.close()
    }
}


// MARK: - Busca e substituição (bloco 4, D3)

extension DocumentWindowController {
    /// ⌘F
    @objc func showFindBar(_ sender: Any?) { search.show(replace: false) }
    /// ⌥⌘F
    @objc func showReplaceBar(_ sender: Any?) { search.show(replace: true) }
    /// ⌘G
    @objc func findNextMatch(_ sender: Any?) { prepareSearch(); search.findNext(backwards: false) }
    /// ⇧⌘G
    @objc func findPreviousMatch(_ sender: Any?) { prepareSearch(); search.findNext(backwards: true) }
    /// ⌘E
    @objc func useSelectionForFind(_ sender: Any?) { search.useSelection() }

    /// ⌘G com a barra fechada usa a última busca (de qualquer janela).
    private func prepareSearch() {
        if !search.isVisible, search.options != SearchController.lastOptions { search.optionsChanged(SearchController.lastOptions) }
    }
}


// MARK: - Ir para a linha e posição do cursor (bloco 4, D4)

extension DocumentWindowController {
    /// Linha e coluna (contadas por caractere, a partir de 1) e o tamanho da seleção,
    /// atualizados logo depois de uma pausa: nunca no caminho da tecla (R3).
    func schedulePositionUpdate() {
        pendingPosition?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.updatePosition() }
        }
        pendingPosition = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: item)
    }

    /// Até onde contar caracteres; além disso, a posição é dada em bytes.
    static let characterCountLimit = 4 << 20

    func updatePosition() {
        pendingPosition = nil
        guard let doc = editorDocument else { positionLabel.stringValue = ""; return }
        let sel = doc.selection
        let line = doc.line(ofByte: sel.head)
        let start = doc.lineStartByte(line)
        var text: String
        if let column = Self.characters(in: doc, line: line, bytes: sel.head - start) {
            text = "Linha \(line + 1), coluna \(column + 1)"
        } else {
            text = "Linha \(line + 1), byte \(sel.head - start + 1) da linha"
        }
        if !sel.isEmpty {
            let n = sel.range.count
            if n <= Self.characterCountLimit {
                let count = doc.text(byteRange: sel.range).count
                text += count == 1 ? " · 1 caractere selecionado" : " · \(count) caracteres selecionados"
            } else {
                text += " · \(n) bytes selecionados"
            }
        }
        if positionLabel.stringValue != text { positionLabel.stringValue = text }
    }

    /// Caracteres (`Character`) nos primeiros `bytes` bytes da linha, lidos por segmentos
    /// (linhas longas não são montadas inteiras); nil acima do limite.
    static func characters(in doc: EditorDocument, line: Int, bytes: Int) -> Int? {
        guard bytes <= characterCountLimit else { return nil }
        var count = 0, start = 0
        while start < bytes, let seg = doc.segment(line: line, start: start, maxBytes: 64 * 1024, preferBreak: false) {
            let segBytes = seg.text.utf8.count
            if start + segBytes <= bytes {
                count += seg.text.count
                guard let next = seg.next else { break }
                start = next
            } else {
                let prefix = seg.text.utf8.prefix(bytes - start)
                count += String(decoding: prefix, as: UTF8.self).count
                break
            }
        }
        return count
    }

    /// ⌘L: pergunta a linha e vai até ela.
    @objc func goToLine(_ sender: Any?) {
        guard let window, let doc = editorDocument else { return }
        let a = NSAlert()
        a.messageText = "Ir para a linha"
        a.informativeText = "Número da linha (1 a \(doc.lineCount)):"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.placeholderString = "Linha"
        field.setAccessibilityLabel("Número da linha")
        a.accessoryView = field
        a.addButton(withTitle: "Ir")
        a.addButton(withTitle: "Cancelar")
        a.window.initialFirstResponder = field
        lastAlert = a
        a.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let n = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
                self?.goTo(line: n)
            }
        }
    }

    /// Leva o cursor ao início da linha `n` (a partir de 1, limitada ao documento) e a
    /// mostra no meio da área visível se estava fora dela.
    func goTo(line n: Int) {
        guard let doc = editorDocument else { return }
        let vp = textView.viewport
        let line = max(1, min(n, doc.lineCount)) - 1
        let clip = textView.contentView
        let top = CGFloat(line) * vp.lineHeight
        let visible = clip.bounds
        if top < visible.minY || top + vp.lineHeight > visible.maxY {
            let maxY = max(0, (textView.documentView?.frame.height ?? 0) - visible.height)
            let scale = window?.backingScaleFactor ?? 2
            let y = min(maxY, max(0, top - (visible.height - vp.lineHeight) / 2))
            clip.scroll(to: NSPoint(x: 0, y: (y * scale).rounded() / scale))
            textView.reflectScrolledClipView(clip)
        }
        vp.applySelection(.caret(doc.lineStartByte(line)))
        window?.makeFirstResponder(vp)
    }
}
