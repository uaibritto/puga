// Bloco 8, parte 2, E4: abertura rápida (ADR 0007, Q8, Q9, Q11).
//
// - Arquivo → Abrir rapidamente… (⇧⌘O), só numa janela de projeto: painel flutuante
//   ligado à janela, com o campo, o estado do índice e a lista de resultados.
// - Seções: documentos abertos primeiro (inclusive arquivos excluídos que estejam abertos
//   e documentos de fora do projeto, marcados como externos); depois o índice. Itens
//   excluídos pelas regras não vêm do índice (D-W28 adiada); pastas não são resultados.
// - A correspondência e a ordem são do núcleo; cada tecla abandona a consulta anterior e
//   a consulta roda fora da thread principal.
// - Estados (Q11): resultados parciais sempre marcados ("Parcial, indexando…"); depois de
//   uma perda de eventos, nunca apresentados como atuais; incompleto com o motivo e
//   "Tentar de novo" (ou "Aguardando o volume" com uma leitura presa); indisponível sem
//   resultados do índice. A seleção é preservada quando o índice termina.
// - Return abre como aba do projeto (ou traz a existente); ⌘Return revela na barra
//   lateral; Esc fecha. Nada da consulta é guardado, registrado ou persistido.

import AppKit

/// Valores da abertura rápida (provisórios, ADR 0007, seção 10).
enum ProjectQuickOpenLimits {
    static let maxResults = 100
    /// Atualização do estado do índice enquanto o painel está aberto.
    static let statusInterval = 0.25
}

/// Um resultado: documento aberto ou arquivo do índice.
struct QuickOpenItem: Equatable {
    enum Source: Equatable {
        case open(external: Bool)
        case index
    }
    let source: Source
    let name: String
    /// Caminho exibido: relativo à raiz (projeto) ou absoluto, com `~` (externo).
    let detail: String
    /// Caminho relativo à raiz, em bytes (nil: documento de fora do projeto).
    let components: [Data]?
    /// Documento aberto (para trazer a janela para a frente).
    let filePath: String?
    /// Chave para preservar a seleção.
    var key: String { filePath ?? detail }
}

/// Linha da lista: um resultado ou o título de uma seção.
enum QuickOpenRow: Equatable {
    case section(String)
    case item(QuickOpenItem)
}

final class QuickOpenPanel: NSPanel {
    var onCommandReturn: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            onCommandReturn?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class QuickOpenController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private weak var owner: DocumentWindowController?
    let panel: QuickOpenPanel
    let field = NSSearchField()
    let statusLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let actionButton = NSButton(title: "Tentar de novo", target: nil, action: nil)
    let table = NSTableView()
    private(set) var rows: [QuickOpenRow] = []
    /// Consulta atual (as respostas de consultas antigas são descartadas).
    private var generation = 0
    private var statusTimer: Timer?
    private(set) var presented: IndexStateKind?
    private var lastFiles: UInt64 = 0
    private var lastStatusText = ""
    private let queue = DispatchQueue(label: "dev.orka.projeto.abertura-rapida", qos: .userInitiated)
    /// Instrumentação (testes): consultas aplicadas e a duração de cada uma, da tecla aos
    /// resultados na lista.
    private(set) var appliedQueries = 0
    private(set) var queryDurations: [Double] = []
    private(set) var announcements: [String] = []
    private var queryStarted = 0.0

    /// Zera a instrumentação (testes).
    func resetTimingForTests() { queryDurations.removeAll() }

    init(owner: DocumentWindowController) {
        self.owner = owner
        panel = QuickOpenPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                               styleMask: [.titled, .fullSizeContentView, .closable], backing: .buffered, defer: true)
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onCommandReturn = { [weak self] in self?.revealSelected() }
        panel.setAccessibilityLabel("Abrir rapidamente")
        build()
    }

    // MARK: Montagem

    private func build() {
        field.placeholderString = "Abrir rapidamente"
        field.setAccessibilityLabel("Abrir rapidamente: nome do arquivo")
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.font = .systemFont(ofSize: 17)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        countLabel.textColor = .tertiaryLabelColor
        countLabel.alignment = .right
        actionButton.target = self
        actionButton.action = #selector(retry(_:))
        actionButton.bezelStyle = .inline
        actionButton.isHidden = true
        let column = NSTableColumn(identifier: .init("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 36
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked(_:))
        table.setAccessibilityLabel("Resultados")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let statusRow = NSStackView(views: [statusLabel, actionButton, countLabel])
        statusRow.orientation = .horizontal
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [field, statusRow, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 30, left: 14, bottom: 14, right: 14)
        for v in [field, statusRow, scroll] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content
    }

    // MARK: Mostrar e fechar

    func show() {
        guard let owner, let parent = owner.window else { return }
        let f = parent.frame
        panel.setFrameTopLeftPoint(NSPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - 60))
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.selectText(nil)
        startStatus()
        refresh()
    }

    func close() {
        statusTimer?.invalidate()
        statusTimer = nil
        generation += 1
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    var isVisible: Bool { panel.isVisible }

    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Consulta

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(+1); return true
        case #selector(NSResponder.moveUp(_:)): moveSelection(-1); return true
        case #selector(NSResponder.insertNewline(_:)): openSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    /// Consulta de novo (tecla, ou o índice terminou de construir). A consulta do índice
    /// roda fora da thread principal; a dos documentos abertos é pequena.
    func refresh() {
        guard let owner, let project = owner.project else { return }
        generation += 1
        let gen = generation
        queryStarted = ProcessInfo.processInfo.systemUptime
        let text = field.stringValue
        let session = project.tree.session
        let ticket = text.isEmpty ? nil : session.beginIndexQuery() // abandona a consulta anterior
        let openDocs = rankOpenDocuments(text)
        let showIndex = presented != .unavailable
        guard let ticket, showIndex else {
            apply(gen: gen, open: openDocs, index: [], total: 0)
            return
        }
        queue.async { [weak self] in
            guard let r = session.queryIndexOffMain(ticket: ticket, text: text), !r.cancelled else { return }
            let items = r.paths.map { p -> QuickOpenItem in
                let comps = p.split(separator: UInt8(ascii: "/")).map { Data($0) }
                let name = String(decoding: comps.last ?? p, as: UTF8.self)
                return QuickOpenItem(source: .index, name: name, detail: String(decoding: p, as: UTF8.self), components: comps, filePath: nil)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(gen: gen, open: openDocs, index: items, total: r.total) }
            }
        }
    }

    /// Documentos abertos que casam com a consulta (todos, com a consulta vazia), na ordem
    /// do núcleo. Os de fora do projeto aparecem como externos.
    private func rankOpenDocuments(_ text: String) -> [QuickOpenItem] {
        guard let owner, let project = owner.project, let app = NSApp.delegate as? AppDelegate else { return [] }
        var root = String(decoding: project.tree.session.rootPath, as: UTF8.self)
        if !root.hasSuffix("/") { root += "/" }
        let home = NSHomeDirectory()
        var items: [QuickOpenItem] = []
        for wc in app.controllers {
            guard let path = wc.filePath else { continue }
            let inside = path.hasPrefix(root)
            let rel = inside ? String(path.dropFirst(root.count)) : nil
            let shown = rel ?? (path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
            let comps = rel.map { $0.split(separator: "/").map { Data($0.utf8) } }
            items.append(QuickOpenItem(source: .open(external: !inside), name: (path as NSString).lastPathComponent, detail: shown, components: comps, filePath: path))
        }
        var seen = Set<String>()
        items = items.filter { seen.insert($0.filePath ?? "").inserted }
        guard !text.isEmpty else { return items }
        let forms = [Data(text.precomposedStringWithCanonicalMapping.utf8), Data(text.decomposedStringWithCanonicalMapping.utf8)]
        let packed = ProjectPacking.pack(items.map { Data($0.detail.utf8) })
        let starts = items.map { UInt32(Data($0.detail.utf8).count - Data($0.name.utf8).count) }
        return quickOpenRank(forms: forms, paths: packed, nameStarts: starts).map { items[Int($0)] }
    }

    private func apply(gen: Int, open: [QuickOpenItem], index: [QuickOpenItem], total: Int) {
        guard gen == generation else { return }
        let previous = selectedItem?.key
        let openPaths = Set(open.compactMap(\.components).map { $0.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/") })
        let fromIndex = index.filter { !openPaths.contains($0.detail) } // já aparece entre os abertos
        var newRows: [QuickOpenRow] = []
        if !open.isEmpty {
            newRows.append(.section("Abertos"))
            newRows += open.map { .item($0) }
        }
        if !fromIndex.isEmpty {
            newRows.append(.section("No projeto"))
            newRows += fromIndex.map { .item($0) }
        }
        rows = newRows
        table.reloadData()
        // A seleção acompanha o mesmo item; senão, o primeiro resultado.
        let target = rows.firstIndex { if case .item(let i) = $0 { i.key == previous } else { false } } ?? rows.firstIndex { if case .item = $0 { true } else { false } }
        if let target { table.selectRowIndexes([target], byExtendingSelection: false); table.scrollRowToVisible(target) }
        countLabel.stringValue = total > fromIndex.count ? "Mostrando \(index.count) de \(total)" : ""
        appliedQueries += 1
        queryDurations.append(ProcessInfo.processInfo.systemUptime - queryStarted)
    }

    // MARK: Estado do índice (Q11)

    private func startStatus() {
        statusTimer?.invalidate()
        updateStatus()
        let t = Timer(timeInterval: ProjectQuickOpenLimits.statusInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatus() }
        }
        RunLoop.main.add(t, forMode: .common)
        statusTimer = t
    }

    /// O estado é lido fora da thread principal (a trava do índice pode estar com uma
    /// consulta).
    private func updateStatus() {
        guard let session = owner?.project?.tree.session else { return }
        queue.async { [weak self] in
            let st = session.indexStatusOffMain()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.statusArrived(st) } }
        }
    }

    private func statusArrived(_ st: (status: IndexStatusData, presented: IndexStateKind)?) {
        guard panel.isVisible else { return }
        let before = presented
        let (text, button, buttonEnabled) = Self.describe(st)
        presented = st?.presented ?? .unavailable
        statusLabel.stringValue = text
        statusLabel.isHidden = text.isEmpty
        actionButton.title = button ?? ""
        actionButton.isHidden = button == nil
        actionButton.isEnabled = buttonEnabled
        if text != lastStatusText {
            lastStatusText = text
            let announce = text.isEmpty ? "Índice disponível" : text
            announcements.append(announce)
            NSAccessibility.post(element: panel, notification: .announcementRequested,
                                 userInfo: [.announcement: announce, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        // Terminou de construir, ou chegaram mais arquivos durante a construção: consulta de
        // novo, preservando a seleção.
        let files = st?.status.files ?? 0
        if (before != presented && before != nil) || (presented == .building && files != lastFiles) {
            lastFiles = files
            refresh()
        }
    }

    /// Texto do estado, o botão e se ele está habilitado.
    static func describe(_ st: (status: IndexStatusData, presented: IndexStateKind)?) -> (String, String?, Bool) {
        guard let st else { return ("Índice indisponível.", nil, false) }
        let s = st.status
        switch st.presented {
        case .building:
            return ("Parcial, indexando… \(s.files.formatted()) arquivos até agora", nil, false)
        case .available:
            return (s.otherVolumeFolders > 0 ? "Pastas de outro volume não são indexadas." : "", nil, false)
        case .incomplete:
            if s.incomplete.first == .volumeNotResponding {
                return ("O volume não responde. Os resultados podem estar desatualizados.", "Aguardando o volume", false)
            }
            let reasons = s.incomplete.map { r -> String in
                switch r {
                case .entryLimit: "limite de 250 mil entradas atingido"
                case .unreadFolders: "\(s.unreadFolders) pasta\(s.unreadFolders == 1 ? "" : "s") não lida\(s.unreadFolders == 1 ? "" : "s")"
                case .ruleFile: "arquivo .gitignore desconsiderado"
                case .unknownCaseSensitivity: "sensibilidade a maiúsculas do volume desconhecida"
                case .volumeNotResponding: "o volume não responde"
                }
            }
            return ("Índice incompleto: " + reasons.joined(separator: "; ") + ".", "Tentar de novo", true)
        case .unavailable:
            switch s.unavailable {
            case .broadRoot: return ("Índice indisponível em pasta ampla. Só os documentos abertos aparecem.", nil, false)
            case .rootUnavailable: return ("Índice indisponível: a pasta do projeto ou o volume não está acessível.", nil, false)
            case .closed, nil: return ("Índice indisponível.", nil, false)
            }
        }
    }

    @objc private func retry(_ sender: Any?) {
        owner?.project?.tree.session.retryIndex()
    }

    // MARK: Seleção e ações

    var selectedItem: QuickOpenItem? {
        let r = table.selectedRow
        guard r >= 0, r < rows.count, case .item(let i) = rows[r] else { return nil }
        return i
    }

    private func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        var r = table.selectedRow
        while true {
            r += delta
            if r < 0 || r >= rows.count { return }
            if case .item = rows[r] { break }
        }
        table.selectRowIndexes([r], byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    @objc private func openClicked(_ sender: Any?) { openSelected() }

    /// Return: abre como aba do projeto (ou traz a aba existente para a frente).
    func openSelected() {
        guard let item = selectedItem, let owner, let app = NSApp.delegate as? AppDelegate else { return }
        close()
        if let path = item.filePath, let wc = app.controllers.first(where: { $0.filePath == path }) {
            wc.window?.makeKeyAndOrderFront(nil)
        } else if let comps = item.components {
            app.openFromProject(components: comps, in: owner)
        }
    }

    /// ⌘Return: revela o item na barra lateral.
    func revealSelected() {
        guard let item = selectedItem, let comps = item.components, let owner, let sidebar = owner.sidebar else { return }
        close()
        if let split = owner.window?.contentViewController as? NSSplitViewController, let first = split.splitViewItems.first, first.isCollapsed {
            first.isCollapsed = false
        }
        sidebar.reveal(comps) { node in
            if node != nil { owner.window?.makeFirstResponder(sidebar.outline) }
        }
    }

    // MARK: Lista

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .section = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .section = rows[row] { 22 } else { 36 }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .section(let title):
            let label = NSTextField(labelWithString: title)
            label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.setAccessibilityLabel(title)
            return label
        case .item(let item):
            let cell = (tableView.makeView(withIdentifier: QuickOpenCell.id, owner: nil) as? QuickOpenCell) ?? QuickOpenCell()
            cell.configure(item)
            return cell
        }
    }
}

/// Linha de resultado: o nome em destaque e o caminho em cor secundária.
final class QuickOpenCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("resultado")
    let nameLabel = NSTextField(labelWithString: "")
    let pathLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        nameLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        pathLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathLabel.textColor = .secondaryLabelColor
        for l in [nameLabel, pathLabel] { l.lineBreakMode = .byTruncatingMiddle; l.translatesAutoresizingMaskIntoConstraints = false; addSubview(l) }
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            pathLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor), pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            pathLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: QuickOpenItem) {
        nameLabel.stringValue = item.name
        let external = item.source == .open(external: true)
        pathLabel.stringValue = external ? "Fora do projeto — \(item.detail)" : item.detail
        // VoiceOver: "nome, caminho" (Q9).
        setAccessibilityLabel(external ? "\(item.name), fora do projeto, \(item.detail)" : "\(item.name), \(item.detail)")
    }
}
