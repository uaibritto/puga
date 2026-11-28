// Bloco 8, P5: barra lateral do projeto (ADR 0006, seção 2, itens 3–6 e 8; D1, D4, C4,
// C5, T7, RB2, RB5, RB6).
//
// - `NSOutlineView` em estilo de lista lateral, baseada em views: só as linhas visíveis
//   têm células (RB2: nada de trabalho por linha fora das visíveis).
// - Uma barra lateral por janela-aba, todas ligadas à mesma `ProjectTree` (D1). Expandir
//   ou recolher numa aba vale para as outras (a expansão é do modelo do núcleo).
// - Itens ocultados pelo Puga (D4): escolha por janela, sem persistir.
// - Mudanças pequenas entram e saem linha a linha, sem animação; mudanças grandes recarregam
//   a pasta. Seleção, expansão e rolagem são preservadas (T7).
// - Estados: na linha da pasta (Verificando…, Possivelmente desatualizada, erro) e, para
//   pastas expandidas sem conteúdo para mostrar, numa linha filha (Carregando…, Demorando…,
//   Pasta vazia, Sem permissão…). Erro e demora nunca aparecem como pasta vazia (RB6).
// - Cabeçalho: estado da raiz (C4). Com "Volume indisponível" ou "O volume não responde",
//   a árvore fica esmaecida (deixa de ser apresentada como atual) e nada é apagado.
// - Teclado: setas (padrão do `NSOutlineView`), Return ou ⌘↓ abre o arquivo; busca por
//   digitação pelo nome exibido. ⌥-clique numa pasta ampla expande só a pasta (C5).

import AppKit

/// `NSOutlineView` com Return para abrir e "Expandir tudo" contido nas pastas amplas.
final class ProjectOutlineView: NSOutlineView {
    /// Pasta ampla: ⌥-clique (expandir com descendentes) equivale à expansão normal (C5).
    var expandsChildrenRecursively = true
    var onActivate: (() -> Void)?

    override func expandItem(_ item: Any?, expandChildren: Bool) {
        super.expandItem(item, expandChildren: expandChildren && expandsChildrenRecursively)
    }

    override func keyDown(with event: NSEvent) {
        let returnKeys: Set<UInt16> = [36, 76] // Return, Enter
        if returnKeys.contains(event.keyCode) && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            onActivate?()
            return
        }
        if event.keyCode == 125 && event.modifierFlags.contains(.command) { // ⌘↓, como no Finder
            onActivate?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Célula: ícone, nome e estado.
final class ProjectCellView: NSTableCellView {
    let statusField = NSTextField(labelWithString: "")
    let icon = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusField.textColor = .secondaryLabelColor
        statusField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusField.lineBreakMode = .byTruncatingTail
        statusField.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        statusField.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        for v in [icon, name, statusField] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        textField = name
        imageView = icon
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusField.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 6),
            statusField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            statusField.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) não é usado") }
}

@MainActor
final class ProjectSidebarController: NSViewController {
    let tree: ProjectTree
    let outline = ProjectOutlineView()
    let headerLabel = NSTextField(wrappingLabelWithString: "")
    let retryButton = NSButton(title: "Tentar de novo", target: nil, action: nil)
    private let headerBox = NSStackView()
    private let scroll = NSScrollView()
    /// D4: mostrar `.git` e `.DS_Store` (por janela, sem persistir).
    private(set) var showsHiddenItems = false
    /// Abrir um arquivo do projeto (a janela decide: aba do projeto, ou a aba existente).
    var openFile: ((ProjectNode) -> Void)?
    /// Expansão vinda do modelo (outra aba, recarga): não volta para o modelo.
    private var mirroring = false
    /// Recargas e atualizações linha a linha aplicadas (testes).
    private(set) var reloads = 0
    private(set) var rowUpdates = 0

    private static let column = NSUserInterfaceItemIdentifier("nome")
    private static let cellID = NSUserInterfaceItemIdentifier("item")

    init(tree: ProjectTree) {
        self.tree = tree
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) não é usado") }

    override func loadView() {
        let column = NSTableColumn(identifier: Self.column)
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.allowsMultipleSelection = false
        outline.allowsTypeSelect = true
        outline.usesAutomaticRowHeights = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(rowClicked(_:))
        outline.doubleAction = #selector(rowDoubleClicked(_:))
        outline.onActivate = { [weak self] in self?.openSelection() }
        outline.expandsChildrenRecursively = !tree.isBroad
        outline.setAccessibilityLabel("Arquivos do projeto")
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        headerLabel.textColor = .secondaryLabelColor
        headerLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        headerLabel.setAccessibilityLabel("Estado do projeto")
        retryButton.controlSize = .small
        retryButton.bezelStyle = .push
        retryButton.target = self
        retryButton.action = #selector(retryRoot(_:))
        headerBox.orientation = .vertical
        headerBox.alignment = .leading
        headerBox.spacing = 4
        headerBox.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        headerBox.addArrangedSubview(headerLabel)
        headerBox.addArrangedSubview(retryButton)

        let v = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 400))
        for sub in [headerBox, scroll] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            headerBox.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor),
            headerBox.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            headerBox.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            headerLabel.widthAnchor.constraint(lessThanOrEqualTo: headerBox.widthAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: headerBox.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        view = v
        tree.addObserver(self)
        updateHeader()
        outline.reloadData()
        reexpandAll(tree.root) // aba nova: a mesma expansão das outras abas (D1)
    }

    /// Deixa de acompanhar a árvore (janela fechando).
    func detach() { tree.removeObserver(self) }

    // MARK: Itens exibidos

    private func node(_ item: Any?) -> ProjectNode? {
        if item == nil { return tree.root }
        return item as? ProjectNode
    }

    func displayChildren(_ node: ProjectNode) -> [ProjectNode] {
        showsHiddenItems ? node.children : node.visibleChildren
    }

    private func displayList(_ node: ProjectNode) -> [AnyObject] {
        var list: [AnyObject] = displayChildren(node)
        if tree.showsPlaceholder(node, showHidden: showsHiddenItems) { list.append(node.placeholder) }
        return list
    }

    /// Nós selecionados.
    var selectedNodes: [ProjectNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ProjectNode }
    }

    private func outlineItem(_ node: ProjectNode) -> Any? { node === tree.root ? nil : node }

    // MARK: Ações

    @objc private func rowClicked(_ sender: Any?) {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? ProjectNode, !n.isFolder else { return }
        openFile?(n)
    }

    @objc private func rowDoubleClicked(_ sender: Any?) {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? ProjectNode, n.isFolder else { return }
        if outline.isItemExpanded(n) { outline.collapseItem(n) } else { outline.expandItem(n) }
    }

    /// Return, Enter, ⌘↓: abre o arquivo selecionado; numa pasta, expande ou recolhe.
    func openSelection() {
        guard let n = selectedNodes.first else { return }
        if n.isFolder {
            if outline.isItemExpanded(n) { outline.collapseItem(n) } else { outline.expandItem(n) }
        } else {
            openFile?(n)
        }
    }

    @objc func toggleHiddenItems(_ sender: Any?) {
        showsHiddenItems.toggle()
        reloadPreserving(nil)
    }

    /// "Atualizar" na pasta selecionada (ou na que contém o arquivo selecionado).
    @objc func refreshSelectedFolder(_ sender: Any?) {
        guard let n = targetFolder(clicked: false) else { return }
        tree.refresh(n)
    }

    @objc private func refreshClicked(_ sender: Any?) {
        if let n = targetFolder(clicked: true) { tree.refresh(n) }
    }

    @objc private func revealClicked(_ sender: Any?) {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard row >= 0, let n = outline.item(atRow: row) as? ProjectNode else { return }
        NSWorkspace.shared.activateFileViewerSelecting([tree.url(of: n)])
    }

    @objc private func openClicked(_ sender: Any?) {
        guard outline.clickedRow >= 0, let n = outline.item(atRow: outline.clickedRow) as? ProjectNode, !n.isFolder else { return }
        openFile?(n)
    }

    @objc private func retryRoot(_ sender: Any?) { tree.retryRoot() }

    private func targetFolder(clicked: Bool) -> ProjectNode? {
        let row = clicked && outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard row >= 0 else { return tree.root }
        let item = outline.item(atRow: row)
        if let p = item as? ProjectPlaceholder { return p.owner }
        guard let n = item as? ProjectNode else { return tree.root }
        if n.isFolder, n.folder != nil { return n }
        return n.parent
    }

    // MARK: Revelar o arquivo atual na árvore (seção 2, item 8)

    /// Revelação em andamento: os componentes que faltam e a pasta cuja listagem se espera.
    private struct Reveal {
        var remaining: [Data]
        var node: ProjectNode
        weak var waiting: ProjectNode?
        let done: ((ProjectNode?) -> Void)?
    }
    private var reveal: Reveal?

    /// Revela o item de caminho `components` (relativo à raiz, em bytes): expande as pastas
    /// do caminho, uma a uma, esperando a listagem de cada uma, e seleciona o item. Para
    /// num erro de listagem ou num nome que não está na pasta (`done(nil)`). Numa pasta
    /// ampla, as pastas do caminho são expandidas como qualquer expansão pedida pelo usuário.
    func reveal(_ components: [Data], done: ((ProjectNode?) -> Void)? = nil) {
        if let previous = reveal { reveal = nil; previous.done?(nil) }
        guard !components.isEmpty, tree.isOpen, !tree.header.treeIsStale else { done?(nil); return }
        reveal = Reveal(remaining: components, node: tree.root, waiting: nil, done: done)
        continueReveal()
    }

    /// Revelação em andamento (testes).
    var isRevealing: Bool { reveal != nil }

    private func continueReveal() {
        guard var r = reveal else { return }
        while true {
            let node = r.node
            if node.state?.error != nil && !node.listed { return finishReveal(nil) }
            guard node.listed else {
                r.waiting = node // continua quando a listagem chegar
                reveal = r
                return
            }
            guard let name = r.remaining.first, let next = node.children.first(where: { $0.name == name }) else {
                return finishReveal(nil)
            }
            r.remaining.removeFirst()
            if next.isPugaHidden && !showsHiddenItems { toggleHiddenItems(nil) } // pedido explícito: mostra
            if r.remaining.isEmpty { return finishReveal(next) }
            guard next.isFolder else { return finishReveal(nil) }
            if !outline.isItemExpanded(next) { outline.expandItem(next) }
            guard next.expanded else { return finishReveal(nil) }
            r.node = next
            r.waiting = nil
            reveal = r
        }
    }

    private func finishReveal(_ node: ProjectNode?) {
        let done = reveal?.done
        reveal = nil
        if let node {
            let row = outline.row(forItem: node)
            if row >= 0 {
                outline.selectRowIndexes([row], byExtendingSelection: false)
                outline.scrollRowToVisible(row)
            }
        }
        done?(node)
    }

    // MARK: Atualização com seleção, expansão e rolagem preservadas

    private func scrollAnchor() -> (AnyObject, CGFloat)? {
        let visible = outline.visibleRect
        let rows = outline.rows(in: visible)
        guard rows.length > 0, let item = outline.item(atRow: rows.location) as AnyObject? else { return nil }
        return (item, outline.rect(ofRow: rows.location).minY - visible.minY)
    }

    private func restore(anchor: (AnyObject, CGFloat)?) {
        guard let (item, offset) = anchor else { return }
        let row = outline.row(forItem: item)
        guard row >= 0, let clip = outline.enclosingScrollView?.contentView else { return }
        let y = outline.rect(ofRow: row).minY - offset
        if abs(clip.bounds.minY - y) > 0.5 {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, y)))
            outline.enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    private func reselect(_ nodes: [ProjectNode]) {
        let rows = IndexSet(nodes.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        if rows != outline.selectedRowIndexes { outline.selectRowIndexes(rows, byExtendingSelection: false) }
    }

    /// Pastas expandidas no modelo voltam a aparecer expandidas.
    private func reexpandChildren(of node: ProjectNode) {
        mirroring = true
        defer { mirroring = false }
        for c in displayChildren(node) where c.expanded && !outline.isItemExpanded(c) { outline.expandItem(c) }
    }

    private func reloadPreserving(_ node: ProjectNode?) {
        let selected = selectedNodes
        let anchor = scrollAnchor()
        reloads += 1
        if let node, node !== tree.root {
            outline.reloadItem(node, reloadChildren: true)
        } else {
            outline.reloadData()
        }
        reexpandAll(node ?? tree.root)
        reselect(selected)
        restore(anchor: anchor)
    }

    private func reexpandAll(_ node: ProjectNode) {
        guard node === tree.root || outline.isItemExpanded(node) else { return }
        reexpandChildren(of: node)
        for c in displayChildren(node) where c.expanded { reexpandAll(c) }
    }

    private func updateHeader() {
        let h = tree.header
        headerLabel.stringValue = h.text ?? ""
        headerBox.isHidden = h.text == nil
        retryButton.isHidden = !tree.canRetryRoot
        // Efeito de segurança da desconexão (C4): a árvore não é apresentada como atual.
        outline.alphaValue = h.treeIsStale ? 0.45 : 1
        outline.setAccessibilityHelp(h.treeIsStale ? h.text : nil)
        outline.expandsChildrenRecursively = !tree.isBroad
    }
}

// MARK: - Fonte de dados e delegado

extension ProjectSidebarController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = node(item), n.expanded || item == nil else { return 0 }
        return displayChildren(n).count + (tree.showsPlaceholder(n, showHidden: showsHiddenItems) ? 1 : 0)
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let n = node(item) ?? tree.root
        let kids = displayChildren(n)
        return index < kids.count ? kids[index] : n.placeholder
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ProjectNode)?.isFolder ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let n = item as? ProjectNode else { return false }
        if mirroring { return true }
        return tree.expand(n)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let n = notification.userInfo?["NSObject"] as? ProjectNode else { return }
        reexpandChildren(of: n)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !mirroring, let n = notification.userInfo?["NSObject"] as? ProjectNode else { return }
        tree.collapse(n)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is ProjectNode }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        tree.setSelection(selectedNodes, from: self)
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        (item as? ProjectNode)?.displayName
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = (outlineView.makeView(withIdentifier: Self.cellID, owner: nil) as? ProjectCellView) ?? {
            let c = ProjectCellView(frame: .zero)
            c.identifier = Self.cellID
            return c
        }()
        configure(cell, item)
        return cell
    }

    /// Texto, ícone e rótulo de acessibilidade (nome, tipo e estado: critério 9).
    func configure(_ cell: ProjectCellView, _ item: Any) {
        if let p = item as? ProjectPlaceholder, let owner = p.owner {
            let text = tree.placeholderText(owner)
            cell.textField?.stringValue = text
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .systemFont(ofSize: NSFont.systemFontSize).withTraits(.italic)
            cell.icon.image = nil
            cell.statusField.stringValue = ""
            cell.toolTip = nil
            cell.setAccessibilityLabel(text)
            cell.setAccessibilityHelp(nil)
            return
        }
        guard let n = item as? ProjectNode else { return }
        cell.textField?.stringValue = n.displayName
        // Excluídos por regra (ADR 0007, Q5) e ocultados pelo Puga visíveis (⇧⌘.): esmaecidos.
        let excluded = n.exclusion.isExcluded
        cell.textField?.textColor = n.isPugaHidden || excluded ? .secondaryLabelColor : .labelColor
        cell.textField?.font = .systemFont(ofSize: NSFont.systemFontSize)
        let (symbol, kind): (String, String) = switch n.kind {
        case .folder: ("folder", "pasta")
        case .file: ("doc", "arquivo")
        case .symlink: ("arrow.turn.up.right", "link simbólico")
        case .other: ("questionmark.square.dashed", "outro tipo")
        }
        cell.icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: kind)
        let status = n.status.text
        cell.statusField.stringValue = status ?? ""
        let explanation = Self.exclusionExplanation(n)
        cell.toolTip = explanation
        cell.setAccessibilityLabel([n.displayName, kind, excluded ? "corresponde a uma regra de exclusão" : nil, status].compactMap { $0 }.joined(separator: ", "))
        cell.setAccessibilityHelp(explanation)
    }

    /// Dica e ajuda do VoiceOver de um item excluído (ADR 0007, Q5): a regra, o arquivo e
    /// a linha. Nunca "ignorado pelo Git": o Puga não sabe o que o Git rastreia.
    static func exclusionExplanation(_ n: ProjectNode) -> String? {
        guard n.exclusion.isExcluded, let r = n.exclusionRule else { return nil }
        let rule = "à regra `\(r.pattern)` em \(r.source), linha \(r.line)"
        return n.exclusion == .excludedInherited ? "Dentro de uma pasta que corresponde \(rule)" : "Corresponde \(rule)"
    }
}

private extension NSFont {
    func withTraits(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
        NSFont(descriptor: fontDescriptor.withSymbolicTraits(traits), size: pointSize) ?? self
    }
}

// MARK: - Mudanças da árvore

extension ProjectSidebarController: ProjectTreeObserver {
    func tree(_ tree: ProjectTree, childrenChanged node: ProjectNode, removed: IndexSet, inserted: IndexSet,
              oldHidden: [Int], reload: Bool) {
        guard isViewLoaded else { return }
        defer { if reveal?.waiting === node { continueReveal() } }
        let isRoot = node === tree.root
        // Pasta não visível ou recolhida nesta barra lateral: só a linha dela.
        guard isRoot || outline.isItemExpanded(node) else {
            if outline.row(forItem: node) >= 0 { outline.reloadItem(node, reloadChildren: true) }
            return
        }
        if reload {
            reloadPreserving(node)
            return
        }
        let selected = selectedNodes
        let anchor = scrollAnchor()
        // Posições em `children` → linhas exibidas (sem os ocultados pelo Puga, se for o caso).
        let removedRows = showsHiddenItems ? removed : Self.visible(removed, hidden: oldHidden)
        let insertedRows = showsHiddenItems ? inserted : Self.visible(inserted, hidden: node.hiddenIndices)
        let parent = outlineItem(node)
        rowUpdates += 1
        if !removedRows.isEmpty { outline.removeItems(at: removedRows, inParent: parent, withAnimation: []) }
        if !insertedRows.isEmpty { outline.insertItems(at: insertedRows, inParent: parent, withAnimation: []) }
        // Uma pasta renomeada sai e entra: volta expandida se o modelo a mantém expandida.
        let shown = displayChildren(node)
        let reinserted = insertedRows.map { shown[$0] }.filter(\.expanded)
        mirroring = true
        for n in reinserted { outline.expandItem(n) }
        mirroring = false
        for n in reinserted { reexpandAll(n) }
        reselect(selected)
        restore(anchor: anchor)
    }

    /// Converte posições em `children` para linhas exibidas sem os ocultados pelo Puga.
    static func visible(_ positions: IndexSet, hidden: [Int]) -> IndexSet {
        guard !hidden.isEmpty else { return positions }
        var out = IndexSet()
        for p in positions where !hidden.contains(p) {
            out.insert(p - hidden.filter { $0 < p }.count)
        }
        return out
    }

    func tree(_ tree: ProjectTree, rowsChanged nodes: [ProjectNode]) {
        guard isViewLoaded else { return }
        defer { if let w = reveal?.waiting, nodes.contains(where: { $0 === w }) { continueReveal() } }
        for n in nodes where n !== tree.root {
            let row = outline.row(forItem: n)
            guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? ProjectCellView else { continue }
            configure(cell, n)
        }
        // Linha de estado da pasta (placeholder), se visível.
        // `row(forItem:)` percorre todas as linhas quando o item não está na árvore: só
        // procura a linha de estado quando ela existe.
        for n in nodes where tree.showsPlaceholder(n, showHidden: showsHiddenItems) {
            let row = outline.row(forItem: n.placeholder)
            if row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? ProjectCellView {
                configure(cell, n.placeholder)
            }
        }
    }

    func tree(_ tree: ProjectTree, expansionChanged node: ProjectNode) {
        guard isViewLoaded, node !== tree.root, outline.row(forItem: node) >= 0 else { return }
        mirroring = true
        defer { mirroring = false }
        if node.expanded && !outline.isItemExpanded(node) {
            outline.expandItem(node)
        } else if !node.expanded && outline.isItemExpanded(node) {
            outline.collapseItem(node)
        }
    }

    func treeHeaderChanged(_ tree: ProjectTree) {
        guard isViewLoaded else { return }
        updateHeader()
    }
}

// MARK: - Menu de contexto e validação

extension ProjectSidebarController: NSMenuDelegate, NSMenuItemValidation {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow
        guard row >= 0 else {
            menu.addItem(withTitle: "Atualizar", action: #selector(refreshClicked(_:)), keyEquivalent: "").target = self
            return
        }
        let item = outline.item(atRow: row)
        if let n = item as? ProjectNode, !n.isFolder {
            menu.addItem(withTitle: "Abrir", action: #selector(openClicked(_:)), keyEquivalent: "").target = self
        }
        if item is ProjectNode {
            menu.addItem(withTitle: "Mostrar no Finder", action: #selector(revealClicked(_:)), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Atualizar", action: #selector(refreshClicked(_:)), keyEquivalent: "").target = self
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleHiddenItems(_:)):
            item.state = showsHiddenItems ? .on : .off
            return true
        case #selector(refreshSelectedFolder(_:)), #selector(refreshClicked(_:)):
            // Sem "Atualizar" enquanto a listagem anterior da pasta não volta (P8, regra A).
            return targetFolder(clicked: item.action == #selector(refreshClicked(_:))).map(tree.canRefresh) ?? false
        default:
            return true
        }
    }
}
