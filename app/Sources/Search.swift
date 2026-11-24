// Busca e substituição no documento (bloco 4, D3).
//
// - Barra de busca acima do texto, no layout da janela (entre a faixa de aviso e o
//   texto; o texto encolhe para baixo dela): campo de busca, campo de substituição (⌥⌘F),
//   anterior/próxima, contagem, "Diferenciar maiúsculas", "Palavra inteira",
//   "Substituir", "Substituir tudo" e "Concluído".
// - A busca roda no núcleo Rust, numa cópia instantânea do texto, numa fila em segundo
//   plano: a digitação não espera por ela. Uma busca nova cancela a anterior; um
//   resultado de uma revisão antiga é descartado.
// - O destaque das ocorrências fica numa camada própria do viewport (TextLayers.swift) e
//   só aparece na revisão da busca; depois de uma edição, uma nova busca é feita.
// - Substituir tudo é uma única unidade de desfazer.
// - A busca é literal: expressões regulares exigiriam a dependência `regex`, não
//   autorizada. O texto buscado não passa pela área de transferência de busca do sistema
//   (privacidade: nada é lido de outros apps); fica só na memória do Orka.

import AppKit
import QuartzCore

@MainActor
final class SearchController: NSObject {
    /// Última busca (compartilhada entre as janelas).
    static var lastOptions = SearchOptions()
    /// Limite de ocorrências guardadas para destaque e navegação (o total conta todas).
    nonisolated static let storedLimit = 1_000_000

    weak var viewport: TextViewport?
    /// Onde a barra entra (acima do texto) e a restrição que fecha esse espaço.
    private weak var host: NSView?
    private let collapsed: NSLayoutConstraint
    let bar = FindBar()

    var options: SearchOptions { didSet { Self.lastOptions = options } }
    /// Ocorrências da última busca concluída.
    private(set) var hits: SearchHits?
    /// Busca em andamento (para cancelar).
    private var running: SearchSnapshotHandle?
    private var generation = 0
    private var pendingSearch: DispatchWorkItem?
    /// Fila das buscas (fora da thread principal).
    private static let queue = DispatchQueue(label: "dev.orka.search", qos: .userInitiated)

    /// Instrumentação (testes): tempo até a primeira ocorrência e até a contagem total.
    private(set) var lastTimings: (first: Double?, all: Double?) = (nil, nil)
    /// Chamado quando uma busca termina (testes).
    var onSearchFinished: (() -> Void)?
    /// Pausa depois de uma edição antes de buscar de novo.
    var editDebounce: TimeInterval = 0.15

    init(viewport: TextViewport, host: NSView, collapsed: NSLayoutConstraint) {
        self.viewport = viewport
        self.host = host
        self.collapsed = collapsed
        options = Self.lastOptions
        super.init()
        bar.controller = self
        bar.translatesAutoresizingMaskIntoConstraints = false
    }

    private(set) var isVisible = false

    /// Põe a barra no espaço acima do texto (ou tira, fechando o espaço).
    private func setBarVisible(_ visible: Bool) {
        guard visible != isVisible, let host else { return }
        isVisible = visible
        if visible {
            host.addSubview(bar)
            collapsed.isActive = false
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                bar.topAnchor.constraint(equalTo: host.topAnchor),
                bar.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            ])
        } else {
            bar.removeFromSuperview()
            collapsed.isActive = true
        }
        host.window?.layoutIfNeeded()
    }
    private var document: EditorDocument? { viewport?.document }

    // MARK: Mostrar e esconder

    /// ⌘F (ou ⌥⌘F com `replace`): mostra a barra e põe o foco no campo de busca.
    func show(replace: Bool) {
        options = Self.lastOptions
        bar.load(options)
        bar.setReplaceVisible(replace || bar.replaceVisible)
        setBarVisible(true)
        bar.window?.makeFirstResponder(bar.searchField)
        bar.searchField.selectText(nil)
        search(selectFirst: false)
    }

    /// Esconde a barra e o destaque; o foco volta ao texto.
    func hide() {
        cancelRunning()
        setBarVisible(false)
        viewport?.searchHighlights = nil
        if let vp = viewport { vp.window?.makeFirstResponder(vp) }
    }

    /// O documento da janela foi trocado (abrir, recarregar): os resultados não valem.
    func documentReplaced() {
        cancelRunning()
        hits = nil
        viewport?.searchHighlights = nil
        if isVisible { search(selectFirst: false) }
    }

    // MARK: Buscar

    /// O texto ou as opções mudaram na barra.
    func optionsChanged(_ new: SearchOptions) {
        options = new
        search(selectFirst: true)
    }

    /// Depois de uma edição no documento: busca de novo (com uma pausa).
    func documentEdited() {
        guard isVisible else {
            // Barra fechada: nada a destacar; ⌘G busca de novo quando for usado.
            if hits != nil { cancelRunning(); hits = nil }
            return
        }
        pendingSearch?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.search(selectFirst: false) }
        }
        pendingSearch = item
        DispatchQueue.main.asyncAfter(deadline: .now() + editDebounce, execute: item)
    }

    private func cancelRunning() {
        pendingSearch?.cancel()
        pendingSearch = nil
        running?.cancel()
        running = nil
        generation += 1
    }

    /// Busca em segundo plano. Com `selectFirst`, seleciona a primeira ocorrência a partir
    /// do início da seleção (busca incremental) assim que ela é encontrada.
    func search(selectFirst: Bool) {
        cancelRunning()
        guard let doc = document, !options.text.isEmpty else {
            hits = nil
            viewport?.searchHighlights = nil
            bar.showCount(nil, current: nil)
            return
        }
        let snapshot = doc.searchSnapshot()
        running = snapshot
        let gen = generation, opts = options, from = doc.selection.range.lowerBound
        let t0 = CACurrentMediaTime()
        Self.queue.async { [weak self] in
            var first: Range<Int>?
            var tFirst: Double?
            if selectFirst {
                first = snapshot.findNext(opts, from: from, backwards: false)
                tFirst = CACurrentMediaTime() - t0
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, gen == self.generation, let first, self.document?.revision == snapshot.revision else { return }
                        self.select(first)
                    }
                }
            }
            let all = snapshot.findAll(opts, limit: SearchController.storedLimit)
            let tAll = CACurrentMediaTime() - t0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    self.running = nil
                    self.lastTimings = (tFirst ?? ((all?.count ?? 0) > 0 ? tAll : nil), tAll)
                    guard let all, self.document?.revision == all.revision else { return }
                    self.hits = all
                    if self.isVisible { self.viewport?.searchHighlights = all }
                    self.updateCount()
                    self.onSearchFinished?()
                }
            }
        }
    }

    /// Resultados que valem para o texto atual.
    private var currentHits: SearchHits? {
        guard let h = hits, let doc = document, h.revision == doc.revision else { return nil }
        return h
    }

    /// Índice da ocorrência igual à seleção, se houver.
    private func selectedIndex(_ h: SearchHits) -> Int? {
        guard let sel = document?.selection.range, !sel.isEmpty else { return nil }
        var lo = 0, hi = h.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if h.range(mid).lowerBound < sel.lowerBound { lo = mid + 1 } else { hi = mid }
        }
        return lo < h.count && h.range(lo) == sel ? lo : nil
    }

    private func updateCount() {
        guard let h = currentHits else { bar.showCount(nil, current: nil); return }
        bar.showCount(h, current: selectedIndex(h).map { $0 + 1 })
    }

    private func select(_ r: Range<Int>) {
        guard let vp = viewport else { return }
        vp.applySelection(TextSelection(anchor: r.lowerBound, head: r.upperBound))
        updateCount()
    }

    // MARK: Navegar

    /// ⌘G / ⇧⌘G / Enter / ⇧Enter: próxima ou anterior, dando a volta no documento.
    func findNext(backwards: Bool) {
        guard let doc = document, !options.text.isEmpty else { return }
        let sel = doc.selection.range
        if let h = currentHits, h.count > 0, h.isComplete || !backwards {
            // Pela lista já calculada: busca binária.
            if backwards {
                var lo = 0, hi = h.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if h.range(mid).lowerBound < sel.lowerBound { lo = mid + 1 } else { hi = mid }
                }
                select(h.range(lo > 0 ? lo - 1 : h.count - 1))
            } else {
                let from = sel.isEmpty ? sel.lowerBound : sel.lowerBound + 1
                var lo = 0, hi = h.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if h.range(mid).lowerBound < from { lo = mid + 1 } else { hi = mid }
                }
                if lo < h.count { select(h.range(lo)) } else if h.isComplete { select(h.range(0)) } else { findNextInBackground(from: from, backwards: false) }
            }
            announce()
            return
        }
        findNextInBackground(from: backwards ? sel.lowerBound : (sel.isEmpty ? sel.lowerBound : sel.lowerBound + 1), backwards: backwards)
    }

    private func findNextInBackground(from: Int, backwards: Bool) {
        guard let doc = document else { return }
        let snapshot = doc.searchSnapshot(), opts = options
        // `from` em limite de caractere: o núcleo arredonda para baixo.
        Self.queue.async { [weak self] in
            let r = snapshot.findNext(opts, from: from, backwards: backwards)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let r, self.document?.revision == snapshot.revision else {
                        if r == nil { NSSound.beep() }
                        return
                    }
                    self.select(r)
                    self.announce()
                }
            }
        }
        if hits == nil || currentHits == nil { search(selectFirst: false) }
    }

    /// VoiceOver: anuncia a posição ("3 de 12").
    private func announce() {
        guard let h = currentHits, let i = selectedIndex(h) else { return }
        NSAccessibility.post(element: bar, notification: .announcementRequested,
                             userInfo: [.announcement: "\(i + 1) de \(h.total)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// ⌘E: usa a seleção como texto de busca (sem a área de transferência de busca).
    func useSelection() {
        guard let doc = document, !doc.selection.isEmpty, doc.selection.range.count <= 4096 else { NSSound.beep(); return }
        var o = options
        o.text = doc.text(byteRange: doc.selection.range)
        options = o
        bar.load(o)
        search(selectFirst: false)
    }

    // MARK: Substituir

    /// Substitui a ocorrência selecionada e vai para a próxima.
    func replaceCurrent(with text: String) {
        guard let vp = viewport, let h = currentHits, selectedIndex(h) != nil else { findNext(backwards: false); return }
        vp.insert(text) // uma unidade de desfazer
        // Próxima depois do texto inserido (a busca nova chega em seguida).
        guard let doc = document else { return }
        let from = doc.selection.head
        findNextInBackground(from: from, backwards: false)
    }

    /// Substitui todas as ocorrências numa única unidade de desfazer. Devolve quantas.
    @discardableResult
    func replaceAll(with text: String, completion: (@MainActor @Sendable (Int) -> Void)? = nil) -> Bool {
        guard let doc = document, !options.text.isEmpty else { completion?(0); return false }
        viewport?.commitComposition()
        viewport?.endTyping()
        if let h = currentHits, h.isComplete {
            apply(h, text: text, completion: completion)
            return true
        }
        // Sem a lista completa (mudou ou passou do limite): busca tudo e aplica.
        cancelRunning()
        let snapshot = doc.searchSnapshot(), opts = options
        Self.queue.async { [weak self] in
            let all = snapshot.findAll(opts, limit: .max)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let all else { completion?(0); return }
                    self.apply(all, text: text, completion: completion)
                }
            }
        }
        return true
    }

    private func apply(_ h: SearchHits, text: String, completion: (@MainActor @Sendable (Int) -> Void)?) {
        guard let doc = document, let vp = viewport, h.count > 0 else {
            bar.showMessage("Nenhuma ocorrência para substituir.")
            completion?(0)
            return
        }
        guard let r = doc.replace(ranges: h.ranges, with: text, revision: h.revision) else {
            // O documento mudou no meio: nada foi alterado; busca de novo.
            search(selectFirst: false)
            completion?(0)
            return
        }
        vp.didEdit(r.change) // um único trecho: as linhas de fora dele não são refeitas
        bar.showMessage(r.count == 1 ? "1 substituição." : "\(r.count) substituições.")
        NSAccessibility.post(element: bar, notification: .announcementRequested, userInfo: [.announcement: bar.countLabel.stringValue])
        search(selectFirst: false)
        completion?(r.count)
    }
}

// MARK: - Barra de busca

@MainActor
final class FindBar: NSView, NSSearchFieldDelegate, NSTextFieldDelegate {
    weak var controller: SearchController?
    let searchField = NSSearchField()
    let replaceField = NSTextField()
    let countLabel = NSTextField(labelWithString: "")
    let caseBox = NSButton(checkboxWithTitle: "Diferenciar maiúsculas", target: nil, action: nil)
    let wordBox = NSButton(checkboxWithTitle: "Palavra inteira", target: nil, action: nil)
    let previousButton = NSButton(title: "Anterior", target: nil, action: nil)
    let nextButton = NSButton(title: "Próxima", target: nil, action: nil)
    let replaceButton = NSButton(title: "Substituir", target: nil, action: nil)
    let replaceAllButton = NSButton(title: "Substituir tudo", target: nil, action: nil)
    let doneButton = NSButton(title: "Concluído", target: nil, action: nil)
    private let replaceRow = NSStackView()
    private(set) var replaceVisible = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 34))
        searchField.placeholderString = "Buscar"
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.setAccessibilityLabel("Buscar")
        replaceField.placeholderString = "Substituir por"
        replaceField.delegate = self
        replaceField.setAccessibilityLabel("Substituir por")
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (b, sel) in [(caseBox, #selector(optionToggled(_:))), (wordBox, #selector(optionToggled(_:))),
                         (previousButton, #selector(previous(_:))), (nextButton, #selector(next(_:))),
                         (replaceButton, #selector(replaceOne(_:))), (replaceAllButton, #selector(replaceAll(_:))),
                         (doneButton, #selector(done(_:)))] {
            b.target = self
            b.action = sel
            b.controlSize = .small
            if b.bezelStyle != .regularSquare, b !== caseBox, b !== wordBox { b.bezelStyle = .push }
        }
        previousButton.setAccessibilityLabel("Ocorrência anterior")
        nextButton.setAccessibilityLabel("Próxima ocorrência")
        for f in [searchField, replaceField] as [NSControl] {
            f.controlSize = .small
            f.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            f.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        }
        let findRow = NSStackView(views: [searchField, previousButton, nextButton, countLabel, caseBox, wordBox, doneButton])
        replaceRow.setViews([replaceField, replaceButton, replaceAllButton], in: .leading)
        for row in [findRow, replaceRow] {
            row.orientation = .horizontal
            row.spacing = 8
        }
        let column = NSStackView(views: [findRow, replaceRow])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            searchField.widthAnchor.constraint(equalTo: replaceField.widthAnchor),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Buscar e substituir")
        setReplaceVisible(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) não é usado")
    }

    override var isFlipped: Bool { true }

    func load(_ o: SearchOptions) {
        if searchField.stringValue != o.text { searchField.stringValue = o.text }
        caseBox.state = o.caseSensitive ? .on : .off
        wordBox.state = o.wholeWord ? .on : .off
    }

    func setReplaceVisible(_ visible: Bool) {
        replaceVisible = visible
        // A altura da barra vem do conteúdo (uma ou duas linhas), pelo layout da janela.
        replaceRow.isHidden = !visible
        window?.layoutIfNeeded()
    }

    private var currentOptions: SearchOptions {
        SearchOptions(text: searchField.stringValue, caseSensitive: caseBox.state == .on, wholeWord: wordBox.state == .on)
    }

    func showCount(_ h: SearchHits?, current: Int?) {
        guard let h else { countLabel.stringValue = searchField.stringValue.isEmpty ? "" : "…"; return }
        if h.total == 0 {
            countLabel.stringValue = "Nenhuma ocorrência"
        } else if let current {
            countLabel.stringValue = "\(current) de \(h.total)"
        } else {
            countLabel.stringValue = h.total == 1 ? "1 ocorrência" : "\(h.total) ocorrências"
        }
    }

    func showMessage(_ text: String) {
        countLabel.stringValue = text
    }

    // MARK: Ações

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSControl) === searchField else { return }
        controller?.optionsChanged(currentOptions)
    }

    @objc private func optionToggled(_ sender: Any?) {
        controller?.optionsChanged(currentOptions)
    }

    @objc func previous(_ sender: Any?) { controller?.findNext(backwards: true) }
    @objc func next(_ sender: Any?) { controller?.findNext(backwards: false) }
    @objc func replaceOne(_ sender: Any?) { controller?.replaceCurrent(with: replaceField.stringValue) }
    @objc func replaceAll(_ sender: Any?) { controller?.replaceAll(with: replaceField.stringValue) }
    @objc func done(_ sender: Any?) { controller?.hide() }

    /// Enter: próxima (⇧Enter: anterior); Esc: fecha a barra.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if control === replaceField {
                controller?.replaceCurrent(with: replaceField.stringValue)
            } else {
                controller?.findNext(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            controller?.hide()
            return true
        default:
            return false
        }
    }
}
