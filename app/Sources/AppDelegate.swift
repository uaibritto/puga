// Aplicativo e documentos (bloco 4, D1): um documento independente por janela, com o
// próprio histórico de edição; abas nativas do macOS (agrupamento de janelas do
// sistema); Novo, Abrir (também pelo Finder, pelo Dock e arrastando), Abrir recente;
// fechar e sair nunca descartam alterações em silêncio.
//
// - Um arquivo já aberto não é aberto de novo: a janela dele vem para a frente (duas
//   cópias independentes do mesmo arquivo poderiam sobrescrever uma à outra).
// - Abrir com uma janela "Sem título" intocada na frente reaproveita essa janela.
// - Arquivos recentes: a lista pública do NSDocumentController (a mesma do Dock), sem
//   NSDocument.
// - Bloco 4, D2: cada janela tem uma cópia de recuperação (Recovery.swift); ao abrir,
//   as cópias deixadas por uma falha são restauradas, cada uma na própria janela.

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Documentos abertos, na ordem em que foram abertos.
    private(set) var controllers: [DocumentWindowController] = []

    /// Lista de recentes (injetável nos testes).
    var recentURLs: () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }
    var noteRecent: (URL) -> Void = { NSDocumentController.shared.noteNewRecentDocumentURL($0) }
    var clearRecents: () -> Void = { NSDocumentController.shared.clearRecentDocuments(nil) }
    /// Apresenta um alerta sem janela de documento (injetável nos testes).
    var presentAlert: (NSAlert) -> Void = { _ = $0.runModal() }
    /// Painel de abrir (injetável nos testes): devolve os arquivos escolhidos.
    var chooseFiles: (@escaping @MainActor ([URL]) -> Void) -> Void = { done in
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true // bloco 8: uma pasta abre como projeto
        panel.allowsMultipleSelection = true
        panel.begin { response in
            MainActor.assumeIsolated { done(response == .OK ? panel.urls : []) }
        }
    }

    let recentMenu = NSMenu(title: "Abrir recente")

    // MARK: Projetos (bloco 8, P5)

    /// Projetos abertos.
    private(set) var projects: [ProjectController] = []
    /// Parâmetros de observação e de listagem dos projetos (injetáveis nos testes).
    /// Valores provisórios: ver `ProjectExplorerProvisional`.
    var projectObservation: ProjectObservationSettings? = ProjectExplorerProvisional.observation
    var projectMaxConcurrentListings = ProjectExplorerProvisional.maxConcurrentListings
    /// Orçamento de descritores do app inteiro (seção 6.2), criado no primeiro projeto.
    lazy var projectBudget = ProjectDescriptorBudget(reserve: ProjectExplorerProvisional.descriptorReserve)

    /// Pasta das cópias de recuperação (injetável nos testes, antes do lançamento).
    var recoveryDirectory = RecoveryStore.defaultDirectory
    /// Pausa e intervalo máximo da cópia de recuperação (testes).
    var recoveryDelays: (idle: TimeInterval, max: TimeInterval) = (2, 30)
    private(set) var recoveryStore: RecoveryStore?
    /// Esta instância cuida das cópias deixadas por uma falha (bloqueio obtido).
    private(set) var ownsRecovery = false

    // MARK: Ciclo do aplicativo

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProjectDescriptorLimit.applyAtLaunch() // P9: limite flexível de descritores (§6.2)
        NSApp.mainMenu = buildMenu()
        startRecovery()
        restoreRecoveredDocuments()
        // Ao voltar ao app, confere os arquivos abertos (além dos eventos do sistema).
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.checkDisk() } }
        }
        NSApp.activate()
    }

    /// Prepara a pasta de recuperação (0700, fora do backup) e tenta o bloqueio.
    func startRecovery() {
        let store = RecoveryStore(directory: recoveryDirectory)
        ownsRecovery = store.prepare()
        recoveryStore = store
    }

    /// Restaura as cópias deixadas por uma falha, cada uma na própria janela, marcadas
    /// como não salvas, com a faixa "Recuperado após falha". Devolve as janelas.
    @discardableResult
    func restoreRecoveredDocuments() -> [DocumentWindowController] {
        guard let store = recoveryStore else { return [] }
        if let reason = store.unavailableReason {
            let a = NSAlert()
            a.messageText = "A recuperação após falha está desativada."
            a.informativeText = "A pasta de recuperação não pôde ser usada com segurança: \(reason)."
            presentAlert(a)
            return []
        }
        guard ownsRecovery else { return [] } // outra instância do Puga cuida delas
        let scan = store.scan()
        var restored: [DocumentWindowController] = []
        for r in scan.recovered {
            let wc = makeController(recoveryID: r.id)
            wc.loadRecovered(r)
            wc.window?.makeKeyAndOrderFront(nil)
            restored.append(wc)
        }
        if !scan.damaged.isEmpty {
            let a = NSAlert()
            a.messageText = scan.damaged.count == 1
                ? "Uma cópia de recuperação estava danificada e não foi restaurada."
                : "\(scan.damaged.count) cópias de recuperação estavam danificadas e não foram restauradas."
            a.informativeText = "Para não abrir texto incompleto, elas não foram usadas. Foram guardadas, sem alteração, em “\(store.damagedDirectory.path)”."
            presentAlert(a)
        }
        return restored
    }

    /// Sem arquivos para abrir no lançamento: um documento novo (se nada foi restaurado).
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { controllers.isEmpty }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        newDocument()
        return true
    }

    /// Finder ("Abrir com", duplo clique), arrastar para o ícone no Dock.
    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Saída normal: as cópias de documentos salvos ou descartados são apagadas, e a
    /// fila de gravação termina antes do fim do processo.
    func applicationWillTerminate(_ notification: Notification) {
        for wc in controllers {
            if wc.hasUnsavedChanges { wc.recovery?.flush() } else { wc.recovery?.discard() }
        }
        recoveryStore?.queue.sync {}
    }

    /// Sair nunca descarta alterações em silêncio: pergunta documento a documento;
    /// "Cancelar" em qualquer um mantém o aplicativo aberto.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for wc in controllers { wc.textView.viewport.commitComposition() } // o texto marcado conta como alteração
        let pending = controllers.filter(\.hasUnsavedChanges)
        guard !pending.isEmpty else { return .terminateNow }
        reviewUnsaved(pending[...]) { ok in NSApp.reply(toApplicationShouldTerminate: ok) }
        return .terminateLater
    }

    /// Pergunta, um de cada vez, pelos documentos com alterações não salvas.
    func reviewUnsaved(_ pending: ArraySlice<DocumentWindowController>, _ done: @escaping (Bool) -> Void) {
        guard let wc = pending.first else { done(true); return }
        wc.window?.makeKeyAndOrderFront(nil)
        wc.confirmUnsavedChanges { [weak self] ok in
            guard ok else { done(false); return }
            self?.reviewUnsaved(pending.dropFirst(), done)
        }
    }

    // MARK: Documentos

    /// Janela nova para `doc` (em cascata a partir da janela da frente).
    private func makeController(recoveryID: String? = nil, project: ProjectController? = nil) -> DocumentWindowController {
        let previous = NSApp.keyWindow ?? controllers.last?.window
        let wc = DocumentWindowController(project: project)
        if let store = recoveryStore {
            let tracker = RecoveryTracker(id: recoveryID ?? UUID().uuidString, store: store)
            tracker.idleDelay = recoveryDelays.idle
            tracker.maxDelay = recoveryDelays.max
            wc.recovery = tracker
        }
        if let previous, let window = wc.window {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: previous.frame.minX, y: previous.frame.maxY)))
        }
        wc.onClose = { [weak self, weak wc] in
            guard let self, let wc else { return }
            self.controllers.removeAll { $0 === wc }
            // Fechar a última aba do projeto o encerra (D7, T5).
            if let project = wc.project, !self.controllers.contains(where: { $0.project === project }) {
                self.finishProject(project)
            }
        }
        wc.onSavedAs = { [weak self] url in self?.noteRecent(url) }
        controllers.append(wc)
        return wc
    }

    /// Menor número livre para "Sem título N" entre as janelas abertas.
    private func nextUntitledName() -> String {
        let used = Set(controllers.compactMap(\.untitledNumber))
        var n = 1
        while used.contains(n) { n += 1 }
        return n == 1 ? "Sem título" : "Sem título \(n)"
    }

    /// Documento novo, vazio e sem arquivo.
    @discardableResult
    func newDocument() -> DocumentWindowController {
        let name = nextUntitledName()
        let wc = makeController()
        wc.loadUntitled(name: name)
        wc.window?.makeKeyAndOrderFront(nil)
        return wc
    }

    @objc func newDocumentWindow(_ sender: Any?) { newDocument() }

    /// Documento novo como aba da janela `parent` (botão "+" da barra de abas).
    @discardableResult
    func newTab(in parent: DocumentWindowController) -> DocumentWindowController {
        let name = nextUntitledName()
        let wc = makeController(project: parent.project)
        wc.loadUntitled(name: name)
        if let parentWindow = parent.window, let window = wc.window {
            parentWindow.addTabbedWindow(window, ordered: .above)
        }
        wc.window?.makeKeyAndOrderFront(nil)
        return wc
    }

    @objc func openDocumentWindow(_ sender: Any?) {
        chooseFiles { [weak self] urls in self?.open(urls) }
    }

    func open(_ urls: [URL]) {
        for url in urls { open(url: url) }
    }

    /// Caminho real (symlinks resolvidos), para reconhecer um arquivo já aberto.
    private static func realPath(_ url: URL) -> String {
        guard let p = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(p) }
        return String(cString: p)
    }

    /// Abre `url` numa janela própria. Se já está aberto, traz a janela para a frente.
    /// Uma falha não cria janela vazia.
    @discardableResult
    func open(url: URL) -> DocumentWindowController? {
        // Bloco 8: uma pasta abre como projeto.
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return openProject(url: url)
        }
        let path = Self.realPath(url)
        if let existing = controllers.first(where: { $0.filePath == path }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let doc: EditorDocument
        do {
            doc = try EditorDocument.open(url: url)
        } catch {
            let a = NSAlert()
            a.messageText = "Não foi possível abrir “\(url.lastPathComponent)”."
            a.informativeText = DocumentWindowController.message(for: error)
            if let window = NSApp.keyWindow, window.attachedSheet == nil {
                a.beginSheetModal(for: window)
            } else {
                presentAlert(a)
            }
            return nil
        }
        // Uma janela "Sem título" intocada na frente é reaproveitada.
        // Uma aba de projeto não recebe arquivos de fora do projeto (abrem como hoje).
        let front = controllers.first { $0.window?.isKeyWindow == true } ?? controllers.last
        let wc = (front?.isPristine == true && front?.project == nil ? front : nil) ?? makeController()
        wc.load(doc)
        wc.window?.makeKeyAndOrderFront(nil)
        noteRecent(URL(fileURLWithPath: doc.info.path))
        return wc
    }

    // MARK: Projetos

    /// Caminho canônico em bytes (links resolvidos), sem passar por `String`.
    static func canonicalBytes(_ url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { fsr -> Data? in
            guard let fsr, let real = realpath(fsr, nil) else { return nil }
            defer { free(real) }
            return Data(bytes: real, count: strlen(real))
        }
    }

    /// Abre a pasta como projeto numa janela própria, com a barra lateral. Uma pasta já
    /// aberta traz a janela dela para a frente.
    @discardableResult
    func openProject(url: URL) -> DocumentWindowController? {
        guard let root = Self.canonicalBytes(url) else {
            let a = NSAlert()
            a.messageText = "Não foi possível abrir “\(url.lastPathComponent)”."
            a.informativeText = "A pasta não existe ou não pôde ser lida."
            presentAlert(a)
            return nil
        }
        if let existing = projects.first(where: { $0.rootPath == root }),
           let wc = controllers.first(where: { $0.project === existing && $0.window?.isKeyWindow == true })
               ?? controllers.first(where: { $0.project === existing }) {
            wc.window?.makeKeyAndOrderFront(nil)
            return wc
        }
        let home = NSHomeDirectory().withCString { Data(bytes: $0, count: strlen($0)) }
        let session = ProjectSession(rootPath: root, home: home, budget: projectBudget,
                                     maxConcurrentListings: projectMaxConcurrentListings, observation: projectObservation)
        let project = ProjectController(rootPath: root, tree: ProjectTree(session: session))
        projects.append(project)
        let wc = makeController(project: project)
        wc.window?.makeKeyAndOrderFront(nil)
        noteRecent(url)
        return wc
    }

    /// Clique num arquivo do projeto: abre como aba do projeto; já aberto, traz a aba dele
    /// para a frente (seção 2, item 6). O caminho é montado em bytes.
    @discardableResult
    func openFromProject(_ node: ProjectNode, in source: DocumentWindowController) -> DocumentWindowController? {
        guard let project = source.project, !node.isFolder else { return nil }
        return openProjectFile(url: project.tree.url(of: node), name: node.displayName, in: source)
    }

    /// Abertura rápida (ADR 0007, Q8): o arquivo do projeto pelo caminho relativo à raiz,
    /// em bytes; abre como aba do projeto, ou traz a aba existente para a frente.
    @discardableResult
    func openFromProject(components: [Data], in source: DocumentWindowController) -> DocumentWindowController? {
        guard let project = source.project, !components.isEmpty else { return nil }
        var path = project.tree.session.rootPath
        for c in components {
            if path.last != UInt8(ascii: "/") { path.append(UInt8(ascii: "/")) }
            path.append(c)
        }
        let url = path.withUnsafeBytes { raw -> URL in
            let bytes = raw.bindMemory(to: Int8.self)
            return URL(fileURLWithFileSystemRepresentation: bytes.baseAddress!, isDirectory: false, relativeTo: nil)
        }
        return openProjectFile(url: url, name: String(decoding: components.last!, as: UTF8.self), in: source)
    }

    private func openProjectFile(url: URL, name: String, in source: DocumentWindowController) -> DocumentWindowController? {
        guard let project = source.project else { return nil }
        let path = Self.realPath(url)
        if let existing = controllers.first(where: { $0.filePath == path }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let doc: EditorDocument
        do {
            doc = try EditorDocument.open(url: url)
        } catch {
            let a = NSAlert()
            a.messageText = "Não foi possível abrir “\(name)”."
            a.informativeText = DocumentWindowController.message(for: error)
            if let window = source.window, window.attachedSheet == nil { a.beginSheetModal(for: window) } else { presentAlert(a) }
            return nil
        }
        // A aba do projeto ainda sem documento é reaproveitada; senão, aba nova no grupo.
        let wc: DocumentWindowController
        if source.editorDocument == nil {
            wc = source
        } else {
            wc = makeController(project: project)
            if let parent = source.window, let window = wc.window { parent.addTabbedWindow(window, ordered: .above) }
        }
        wc.load(doc)
        wc.window?.makeKeyAndOrderFront(nil)
        return wc
    }

    /// "Fechar projeto": fecha todas as abas dele, perguntando pelos documentos não salvos.
    func closeProject(_ project: ProjectController) {
        let tabs = controllers.filter { $0.project === project }
        for wc in tabs { wc.textView.viewport.commitComposition() }
        reviewUnsaved(tabs.filter(\.hasUnsavedChanges)[...]) { [weak self] ok in
            guard ok, let self else { return }
            for wc in self.controllers.filter({ $0.project === project }) { wc.window?.close() }
        }
    }

    /// Encerra o projeto (T5): observação parada, trabalho cancelado, modelo liberado.
    private func finishProject(_ project: ProjectController) {
        project.tree.close()
        projects.removeAll { $0 === project }
    }

    @objc func openRecentDocument(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        open(url: url)
    }

    @objc func clearRecentDocuments(_ sender: Any?) {
        clearRecents()
    }

    // MARK: Menus

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Sobre o Puga", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Ocultar o Puga", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Encerrar o Puga", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "Arquivo")
        fileMenu.addItem(withTitle: "Novo", action: #selector(newDocumentWindow(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Abrir…", action: #selector(openDocumentWindow(_:)), keyEquivalent: "o")
        // ADR 0007, Q9: abertura rápida, só numa janela de projeto.
        let quickOpen = fileMenu.addItem(withTitle: "Abrir rapidamente…", action: #selector(DocumentWindowController.showQuickOpen(_:)), keyEquivalent: "o")
        quickOpen.keyEquivalentModifierMask = [.command, .shift]
        let recentItem = fileMenu.addItem(withTitle: "Abrir recente", action: nil, keyEquivalent: "")
        recentMenu.delegate = self
        recentItem.submenu = recentMenu
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Fechar", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(withTitle: "Fechar projeto", action: #selector(DocumentWindowController.closeProject(_:)), keyEquivalent: "")
        fileMenu.addItem(withTitle: "Salvar", action: #selector(DocumentWindowController.saveDocument(_:)), keyEquivalent: "s")
        let saveAs = fileMenu.addItem(withTitle: "Salvar como…", action: #selector(DocumentWindowController.saveDocumentAs(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Editar")
        editMenu.addItem(withTitle: "Desfazer", action: #selector(TextViewport.undo(_:)), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "Refazer", action: #selector(TextViewport.redo(_:)), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Recortar", action: #selector(TextViewport.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copiar", action: #selector(TextViewport.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Colar", action: #selector(TextViewport.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Selecionar tudo", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        // Busca e substituição (D3).
        editMenu.addItem(.separator())
        let findItem = editMenu.addItem(withTitle: "Buscar", action: nil, keyEquivalent: "")
        let findMenu = NSMenu(title: "Buscar")
        findMenu.addItem(withTitle: "Buscar…", action: #selector(DocumentWindowController.showFindBar(_:)), keyEquivalent: "f")
        let replaceItem = findMenu.addItem(withTitle: "Buscar e substituir…", action: #selector(DocumentWindowController.showReplaceBar(_:)), keyEquivalent: "f")
        replaceItem.keyEquivalentModifierMask = [.command, .option]
        findMenu.addItem(withTitle: "Buscar próxima", action: #selector(DocumentWindowController.findNextMatch(_:)), keyEquivalent: "g")
        let previousItem = findMenu.addItem(withTitle: "Buscar anterior", action: #selector(DocumentWindowController.findPreviousMatch(_:)), keyEquivalent: "g")
        previousItem.keyEquivalentModifierMask = [.command, .shift]
        findMenu.addItem(withTitle: "Usar seleção para buscar", action: #selector(DocumentWindowController.useSelectionForFind(_:)), keyEquivalent: "e")
        findItem.submenu = findMenu
        editMenu.addItem(withTitle: "Ir para a linha…", action: #selector(DocumentWindowController.goToLine(_:)), keyEquivalent: "l")
        // Bloco 7: símbolos do documento (⌃6, como os "itens do documento" do Xcode).
        let symbolsItem = editMenu.addItem(withTitle: "Símbolos do documento…", action: #selector(DocumentWindowController.showDocumentSymbols(_:)), keyEquivalent: "6")
        symbolsItem.keyEquivalentModifierMask = [.control]
        // Operações de linha (bloco 5), com os atalhos do Xcode (⇧⌘K: convenção de editores).
        let linesItem = editMenu.addItem(withTitle: "Linhas", action: nil, keyEquivalent: "")
        let linesMenu = NSMenu(title: "Linhas")
        let up = linesMenu.addItem(withTitle: "Mover linha para cima", action: #selector(TextViewport.moveLinesUp(_:)), keyEquivalent: "[")
        up.keyEquivalentModifierMask = [.command, .option]
        let down = linesMenu.addItem(withTitle: "Mover linha para baixo", action: #selector(TextViewport.moveLinesDown(_:)), keyEquivalent: "]")
        down.keyEquivalentModifierMask = [.command, .option]
        linesMenu.addItem(withTitle: "Duplicar linha", action: #selector(TextViewport.duplicateLines(_:)), keyEquivalent: "d")
        let delete = linesMenu.addItem(withTitle: "Apagar linha", action: #selector(TextViewport.deleteLines(_:)), keyEquivalent: "k")
        delete.keyEquivalentModifierMask = [.command, .shift]
        linesItem.submenu = linesMenu
        editItem.submenu = editMenu
        main.addItem(editItem)

        // Bloco 8, P5: Visualizar (barra lateral e itens ocultados pelo Puga, D4).
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "Visualizar")
        let sidebarItem = viewMenu.addItem(withTitle: "Mostrar ou ocultar a barra lateral", action: #selector(DocumentWindowController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebarItem.keyEquivalentModifierMask = [.command, .control]
        let hiddenItem = viewMenu.addItem(withTitle: "Mostrar itens ocultados pelo Puga", action: #selector(DocumentWindowController.toggleHiddenItems(_:)), keyEquivalent: ".")
        hiddenItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(withTitle: "Atualizar pasta", action: #selector(DocumentWindowController.refreshProjectFolder(_:)), keyEquivalent: "")
        // Seção 2, item 8: revelar o arquivo atual na árvore (⇧⌘J, como no Xcode).
        let revealItem = viewMenu.addItem(withTitle: "Revelar na barra lateral", action: #selector(DocumentWindowController.revealInProject(_:)), keyEquivalent: "j")
        revealItem.keyEquivalentModifierMask = [.command, .shift]
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        // Menu Janela: o AppKit acrescenta a lista de janelas e os comandos das abas
        // nativas (mostrar a barra de abas, mesclar janelas, mover aba para nova janela).
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Janela")
        windowMenu.addItem(withTitle: "Minimizar", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Trazer tudo para a frente", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        return main
    }
}

extension AppDelegate: NSMenuDelegate {
    /// "Abrir recente": refeito a cada abertura do menu, a partir da lista do sistema.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        let urls = recentURLs()
        for url in urls {
            let item = menu.addItem(withTitle: FileManager.default.displayName(atPath: url.path), action: #selector(openRecentDocument(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Limpar menu", action: urls.isEmpty ? nil : #selector(clearRecentDocuments(_:)), keyEquivalent: "")
        clear.target = self
    }
}
