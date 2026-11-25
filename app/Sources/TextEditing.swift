// Interação de edição na TextViewport (bloco 3, E3): cursor, seleção, teclado, mouse e
// área de transferência. Toda alteração passa pelo núcleo (`replaceSelection`); aqui só
// se calculam posições (limites de `Character`, via TextNavigation) e geometria.
// Fora do E3: desfazer pelo menu (E4), desenho incremental (E5), exibição do texto
// marcado do método de entrada (E6) e acessibilidade completa (E7).

import AppKit
import CoreText

extension TextViewport {
    // MARK: Geometria

    /// Offset UTF-16 de um offset de byte dentro de `text`.
    static func utf16Offset(in text: String, byteOffset o: Int) -> Int {
        let idx = text.utf8.index(text.utf8.startIndex, offsetBy: max(0, min(o, text.utf8.count)))
        return text.utf16.distance(from: text.utf16.startIndex, to: idx)
    }

    /// Byte do limite de `Character` mais próximo do índice UTF-16 `u` em `text`.
    static func nearestCharacterBoundary(in text: String, utf16 u: Int) -> Int {
        var best = 0, bestDistance = Int.max
        var i = text.startIndex
        while true {
            let d = abs(text.utf16.distance(from: text.utf16.startIndex, to: i) - u)
            if d < bestDistance { bestDistance = d; best = text.utf8.distance(from: text.utf8.startIndex, to: i) }
            if i == text.endIndex { break }
            i = text.index(after: i)
        }
        return best
    }

    private func isShort(_ vl: VisibleLine) -> Bool { vl.isComplete && vl.utf16Length <= Self.segmentThreshold }

    private func cachedLine(_ vl: VisibleLine) -> CTLine {
        if let l = lineCache[vl.index] { return l }
        let l = compose(vl.text)
        lineCache[vl.index] = l
        return l
    }

    /// Mede os segmentos de uma linha longa até cobrir o byte `o` ou a posição `x`.
    func measuredSegments(_ line: Int, untilByte o: Int = .max, untilX x: CGFloat = .greatestFiniteMagnitude) -> SegmentedLine {
        let s = segmented[line] ?? SegmentedLine()
        segmented[line] = s
        while let next = s.nextStart, (s.entries.last.map { $0.start + $0.bytes } ?? 0) <= o, s.measuredWidth <= x {
            guard let doc = document, let seg = doc.segment(line: line, start: next) else { s.nextStart = nil; break }
            let ct = compose(seg.text)
            let w = Self.width(ct), bytes = seg.text.utf8.count
            // Guarda a composição do segmento procurado (o do byte `o` ou da posição
            // `x`), que é usado logo em seguida; os demais só foram medidos.
            if (seg.start...(seg.start + bytes)).contains(o) || (s.measuredWidth...(s.measuredWidth + w)).contains(x) {
                segmentCache[SegmentKey(line: line, index: s.entries.count)] = ct
            }
            s.entries.append(.init(start: seg.start, bytes: bytes, x: s.measuredWidth, width: w, units: seg.text.utf16.count, window: seg.window))
            s.nextStart = seg.next
        }
        return s
    }

    private func segmentLine(_ line: Int, _ i: Int, _ e: SegmentedLine.Entry) -> (CTLine, String)? {
        guard let text = document?.segment(line: line, start: e.start)?.text else { return nil }
        let key = SegmentKey(line: line, index: i)
        if let ct = segmentCache[key] { return (ct, text) }
        let ct = compose(text)
        segmentCache[key] = ct
        return (ct, text)
    }

    /// Posição horizontal (coordenadas da linha) do byte `o` dentro da linha.
    func xOffset(line vl: VisibleLine, offset o: Int) -> CGFloat {
        if isShort(vl) {
            return Self.caretX(cachedLine(vl), Self.utf16Offset(in: vl.text, byteOffset: o))
        }
        let s = measuredSegments(vl.index, untilByte: o)
        guard let i = s.entries.lastIndex(where: { $0.start <= o }) else { return 0 }
        let e = s.entries[i]
        guard let (ct, text) = segmentLine(vl.index, i, e) else { return e.x }
        return e.x + Self.caretX(ct, Self.utf16Offset(in: text, byteOffset: o - e.start))
    }

    /// Byte do documento mais próximo da posição horizontal `x` na linha `line`.
    func position(inLine line: Int, x: CGFloat) -> Int {
        guard let doc = document, let vl = doc.visibleLines(first: line, count: 1).first else { return document?.byteLength ?? 0 }
        if x <= 0 { return vl.startByte }
        if isShort(vl) {
            let u = CTLineGetStringIndexForPosition(cachedLine(vl), CGPoint(x: x, y: 0))
            return vl.startByte + Self.nearestCharacterBoundary(in: vl.text, utf16: u)
        }
        let s = measuredSegments(line, untilX: x)
        guard let i = s.entries.lastIndex(where: { $0.x <= x }) else { return vl.startByte }
        let e = s.entries[i]
        guard let (ct, text) = segmentLine(line, i, e) else { return vl.startByte + e.start }
        let u = CTLineGetStringIndexForPosition(ct, CGPoint(x: x - e.x, y: 0))
        return vl.startByte + e.start + Self.nearestCharacterBoundary(in: text, utf16: u)
    }

    /// Byte sob um ponto da view.
    func position(at point: NSPoint) -> Int {
        guard let doc = document, doc.lineCount > 0 else { return 0 }
        let line = max(0, min(doc.lineCount - 1, Int(floor((point.y + frame.minY) / lineHeight))))
        return position(inLine: line, x: point.x - (gutterWidth + textInset) + frame.minX)
    }

    /// Retângulo do cursor no byte `p` (coordenadas desta view).
    func caretRect(at p: Int) -> NSRect {
        guard let doc = document, let vl = doc.visibleLines(first: doc.line(ofByte: p), count: 1).first else { return .zero }
        let x = gutterWidth + textInset - frame.minX + xOffset(line: vl, offset: p - vl.startByte)
        return NSRect(x: x, y: CGFloat(vl.index) * lineHeight - frame.minY, width: 1.5, height: lineHeight)
    }

    /// Rola o mínimo necessário para o cursor ficar visível.
    func scrollCaretToVisible() {
        guard let sv = scrollView, let doc = document else { return }
        // Durante a composição, o cursor está dentro do texto marcado.
        let caretLine: Int, x: CGFloat
        if let c = composition, let g = compositionGeometry(), let cx = compositionX(c.selected.location) {
            caretLine = g.line
            x = cx
        } else {
            guard let vl = doc.visibleLines(first: doc.line(ofByte: doc.selection.head), count: 1).first else { return }
            caretLine = vl.index
            x = xOffset(line: vl, offset: doc.selection.head - vl.startByte)
        }
        let textWidth = bounds.width - gutterWidth - 2 * textInset
        if growTextWidth(to: x + 4 * advance) { updateSpacerSize() }
        var origin = sv.contentView.bounds.origin
        if x < origin.x { origin.x = max(0, x - 4 * advance) } else if x > origin.x + textWidth { origin.x = x - textWidth + 4 * advance }
        let top = CGFloat(caretLine) * lineHeight
        if top < origin.y { origin.y = top } else if top + lineHeight > origin.y + bounds.height { origin.y = top + lineHeight - bounds.height }
        // Em pixels inteiros: as camadas de linha só se movem, sem redesenhar (R3).
        let scale = window?.backingScaleFactor ?? 2
        origin = NSPoint(x: (origin.x * scale).rounded() / scale, y: (origin.y * scale).rounded() / scale)
        if origin != sv.contentView.bounds.origin {
            sv.contentView.scroll(to: origin)
            sv.reflectScrolledClipView(sv.contentView)
        }
    }

    // MARK: Seleção e edição

    func applySelection(_ s: TextSelection, keepGoal: Bool = false) {
        guard let doc = document else { return }
        endTyping() // mover o cursor encerra o grupo de digitação
        doc.setSelection(s)
        if !keepGoal { goalX = nil }
        restartBlink()
        scrollCaretToVisible()
        needsDisplay = true
        postSelectionChanged(extend: !s.isEmpty)
        onSelectionChange?()
    }

    private func move(to p: Int, extend: Bool, keepGoal: Bool = false) {
        guard let doc = document else { return }
        applySelection(extend ? TextSelection(anchor: doc.selection.anchor, head: p) : .caret(p), keepGoal: keepGoal)
    }

    /// Substitui a seleção por `text` como uma unidade própria de desfazer (colar,
    /// Enter, Tab, método de entrada).
    func insert(_ text: String) {
        guard let doc = document else { return }
        if pendingAccessibilityEdit == nil { accessibilityEdit(.insert, text) }
        endTyping()
        didEdit(doc.replaceSelection(with: text))
    }

    /// Apaga `r` como uma unidade própria de desfazer (seleção, palavra, até o início).
    private func delete(_ r: Range<Int>) {
        guard let doc = document, !r.isEmpty else { return }
        endTyping()
        // Apagar a seleção atual mantém a direção dela (âncora e cabeça), para que o
        // ⌘Z restaure a seleção exatamente como estava (inclusive invertida).
        if doc.selection.range != r { doc.setSelection(TextSelection(anchor: r.lowerBound, head: r.upperBound)) }
        if pendingAccessibilityEdit == nil { accessibilityEdit(.delete, r.count <= 16 * 1024 ? doc.text(byteRange: r) : "") }
        didEdit(doc.replaceSelection(with: ""))
    }

    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    /// Encerra o grupo de digitação ou exclusão aberto.
    func endTyping() {
        guard coalescing != nil else { return }
        document?.endUndoGroup()
        coalescing = nil
    }

    /// Continua o grupo aberto, ou abre outro, para uma tecla do tipo `kind` em `head`.
    private func joinTyping(_ kind: TypingKind, at head: Int, startsWord: Bool, selectionEmpty: Bool) {
        let now = clock()
        if let c = coalescing, c.kind == kind, selectionEmpty, head == c.expectedHead, now - c.lastTime < Self.typingPause,
           !(kind == .inserting && startsWord && !c.lastWasWord) {
            return
        }
        endTyping()
        document?.beginUndoGroup()
        coalescing = Coalescing(kind: kind, lastTime: now, expectedHead: head, lastWasWord: false)
    }

    /// Digitação pelo teclado: agrupada por pausa (1 s) e por palavra.
    func typeText(_ text: String) {
        guard let doc = document, !text.isEmpty else { return }
        // `}`, `]` ou `)` numa linha só com indentação: o fechamento volta um nível (D4).
        // Fora desse caso, nada muda (nem o agrupamento da digitação, E4).
        if text == "}" || text == "]" || text == ")", doc.selection.isEmpty, let change = doc.typeCloser(text) {
            coalescing = nil // o núcleo fechou o grupo aberto e criou uma unidade própria
            accessibilityEdit(.typing, text)
            didEdit(change)
            return
        }
        let s = doc.selection
        joinTyping(.inserting, at: s.head, startsWord: text.first.map(Self.isWord) ?? false, selectionEmpty: s.isEmpty)
        accessibilityEdit(.typing, text)
        let change = doc.replaceSelection(with: text)
        coalescing?.lastTime = clock()
        coalescing?.expectedHead = doc.selection.head
        coalescing?.lastWasWord = text.last.map(Self.isWord) ?? false
        didEdit(change)
    }

    /// ⌫ e ⌦ de um caractere: agrupados por pausa enquanto o cursor não pula.
    private func deleteKey(_ r: Range<Int>) {
        guard let doc = document, !r.isEmpty else { return }
        joinTyping(.deleting, at: doc.selection.head, startsWord: false, selectionEmpty: doc.selection.isEmpty)
        doc.setSelection(TextSelection(anchor: r.lowerBound, head: r.upperBound))
        accessibilityEdit(.delete, doc.text(byteRange: r))
        let change = doc.replaceSelection(with: "")
        coalescing?.lastTime = clock()
        coalescing?.expectedHead = doc.selection.head
        didEdit(change)
    }

    // MARK: Desfazer e refazer (⌘Z, ⇧⌘Z)

    @objc func undo(_ sender: Any?) {
        guard let doc = document else { return }
        discardComposition() // desfazer age sobre o que já está no documento
        endTyping()
        guard let changes = doc.undo() else { return }
        didChange(changes)
    }

    @objc func redo(_ sender: Any?) {
        guard let doc = document else { return }
        discardComposition()
        endTyping()
        guard let changes = doc.redo() else { return }
        didChange(changes)
    }

    /// Depois de uma edição: invalida só as linhas afetadas e avisa a janela.
    func didEdit(_ change: EditChange?) {
        guard let change else { return }
        didChange([change])
    }

    /// Invalida as linhas afetadas por uma ou mais alterações (edição, desfazer, refazer).
    func didChange(_ changes: [EditChange]) {
        guard let doc = document, !changes.isEmpty else { return }
        // Muitas alterações (substituir tudo e o desfazer dele, D3): tudo a partir da
        // primeira linha alterada é refeito, sem percorrer cada uma.
        // Um trecho que troca muitas linhas sem mudar a contagem (substituir tudo):
        // idem, em vez de refazer linha a linha.
        if changes.count > 64 || changes.contains(where: { !$0.lineCountChanged && $0.lastLine - $0.firstLine > 256 }) {
            didChangeBroadly(from: changes.map(\.firstLine).min() ?? 0)
            return
        }
        // Linha longa: os segmentos antes do ponto editado continuam válidos (E5). Só
        // com uma alteração: com várias (desfazer um grupo), os offsets na linha de
        // cada uma não são os do texto final, e a linha é refeita inteira.
        var partial: (line: Int, keep: Int)?
        if changes.count == 1, let c = changes.first, let s = segmented[c.firstLine] {
            partial = (c.firstLine, s.truncate(atByte: c.start - doc.lineStartByte(c.firstLine)))
        }
        func dropLine(_ line: Int) {
            lineCache[line] = nil
            lineInfo[line] = nil
            if let p = partial, p.line == line {
                if segmentCache.keys.contains(where: { $0.line == line && $0.index >= p.keep }) {
                    segmentCache = segmentCache.filter { $0.key.line != line || $0.key.index < p.keep }
                }
            } else {
                segmented[line] = nil
                if segmentCache.keys.contains(where: { $0.line == line }) {
                    segmentCache = segmentCache.filter { $0.key.line != line }
                }
            }
        }
        if changes.count == 1, let c = changes.first, c.lineCountChanged {
            // Uma alteração que muda a contagem (Enter, apagar quebras, colar): as linhas
            // substituídas são refeitas; as de depois só mudam de número, e caches e
            // camadas as acompanham sem recompor nem redesenhar (R3).
            let oldLast = c.firstLine + c.removedLineBreaks
            for line in c.firstLine...oldLast { dropLine(line) }
            let delta = c.insertedLineBreaks - c.removedLineBreaks
            func moved(_ k: Int) -> Int? { k <= c.firstLine ? k : (k <= oldLast ? nil : k + delta) }
            lineCache = Dictionary(uniqueKeysWithValues: lineCache.compactMap { k, v in moved(k).map { ($0, v) } })
            lineInfo = Dictionary(uniqueKeysWithValues: lineInfo.compactMap { k, v in moved(k).map { m in (m, VisibleLine(index: m, startByte: v.startByte, text: v.text, coveredBytes: v.coveredBytes, byteLength: v.byteLength, utf16Length: v.utf16Length)) } })
            segmented = Dictionary(uniqueKeysWithValues: segmented.compactMap { k, v in moved(k).map { ($0, v) } })
            segmentCache = Dictionary(uniqueKeysWithValues: segmentCache.compactMap { k, v in moved(k.line).map { (SegmentKey(line: $0, index: k.index), v) } })
            shiftLayers(after: c.firstLine, replacedThrough: oldLast, by: delta)
        } else if let first = changes.filter(\.lineCountChanged).map(\.firstLine).min() {
            // Várias alterações (desfazer um grupo): tudo a partir da primeira é refeito.
            dropLine(first)
            lineCache = lineCache.filter { $0.key <= first }
            lineInfo = lineInfo.filter { $0.key < first }
            segmented = segmented.filter { $0.key <= first }
            segmentCache = segmentCache.filter { $0.key.line <= first }
        }
        if changes.contains(where: \.lineCountChanged) {
            let digits = String(max(doc.lineCount, 1)).count
            gutterWidth = CGFloat(max(digits, 2)) * advance + 2 * textInset + 4
        }
        // Sem mudar a contagem, a alteração ainda pode trocar várias linhas por outras
        // tantas (colar "x\ny" sobre "a\nb"): todas são refeitas.
        for c in changes where !c.lineCountChanged {
            for line in c.firstLine...c.lastLine { dropLine(line) }
        }
        goalX = nil
        updateSpacerSize()
        restartBlink()
        scrollCaretToVisible()
        // Destaque (bloco 6): o núcleo já deslocou os estilos; pede um resultado novo.
        syntax?.edited()
        // As camadas comparam o plano de cada linha: só as que mudaram são redesenhadas.
        needsDisplay = true
        onChange?()
        postValueChanged()
    }

    /// Invalida tudo a partir da linha `first` (substituir tudo, D3): as camadas comparam
    /// o plano de cada linha e só redesenham as que mudaram.
    func didChangeBroadly(from first: Int) {
        guard let doc = document else { return }
        lineCache = lineCache.filter { $0.key < first }
        lineInfo = lineInfo.filter { $0.key < first }
        segmented = segmented.filter { $0.key < first }
        segmentCache = segmentCache.filter { $0.key.line < first }
        let digits = String(max(doc.lineCount, 1)).count
        gutterWidth = CGFloat(max(digits, 2)) * advance + 2 * textInset + 4
        goalX = nil
        updateSpacerSize()
        restartBlink()
        scrollCaretToVisible()
        syntax?.edited()
        needsDisplay = true
        onChange?()
        postValueChanged()
    }

    // MARK: Cursor piscante

    func restartBlink() {
        caretOn = true
        blinkTimer?.invalidate()
        guard window?.firstResponder === self else { return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.caretOn.toggle()
                // Só a camada do cursor muda (nenhuma linha é redesenhada).
                self.needsDisplay = true
            }
        }
    }

    override var acceptsFirstResponder: Bool { document != nil }

    /// Um clique numa janela inativa já posiciona o cursor, como no NSTextView: sem isso,
    /// o primeiro clique só ativava a janela e o cursor ficava onde estava (o Enter
    /// seguinte quebrava a linha errada; validação manual da D4).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { document != nil }

    override func becomeFirstResponder() -> Bool {
        defer { restartBlink(); needsDisplay = true }
        return true
    }

    override func resignFirstResponder() -> Bool {
        commitComposition() // perder o foco confirma o texto marcado
        blinkTimer?.invalidate()
        blinkTimer = nil
        needsDisplay = true
        return true
    }

    // MARK: Teclado

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        // Um comando que chega durante a composição (o método de entrada não o tratou)
        // confirma o texto marcado antes de agir.
        commitComposition()
        if responds(to: selector) { perform(selector, with: nil) }
    }

    private var head: Int { document?.selection.head ?? 0 }

    @objc override func moveLeft(_ sender: Any?) { accessibilityMove(.character, .previous);
        guard let doc = document else { return }
        let s = doc.selection
        move(to: s.isEmpty ? doc.positionLeft(of: s.head) : s.range.lowerBound, extend: false)
    }
    @objc override func moveRight(_ sender: Any?) { accessibilityMove(.character, .next);
        guard let doc = document else { return }
        let s = doc.selection
        move(to: s.isEmpty ? doc.positionRight(of: s.head) : s.range.upperBound, extend: false)
    }
    @objc override func moveLeftAndModifySelection(_ sender: Any?) { accessibilityMove(.character, .previous); if let d = document { move(to: d.positionLeft(of: head), extend: true) } }
    @objc override func moveRightAndModifySelection(_ sender: Any?) { accessibilityMove(.character, .next); if let d = document { move(to: d.positionRight(of: head), extend: true) } }
    @objc override func moveWordLeft(_ sender: Any?) { accessibilityMove(.word, .previous); if let d = document { move(to: d.wordLeft(of: head), extend: false) } }
    @objc override func moveWordRight(_ sender: Any?) { accessibilityMove(.word, .next); if let d = document { move(to: d.wordRight(of: head), extend: false) } }
    @objc override func moveWordLeftAndModifySelection(_ sender: Any?) { accessibilityMove(.word, .previous); if let d = document { move(to: d.wordLeft(of: head), extend: true) } }
    @objc override func moveWordRightAndModifySelection(_ sender: Any?) { accessibilityMove(.word, .next); if let d = document { move(to: d.wordRight(of: head), extend: true) } }

    private func lineBounds(_ p: Int) -> (start: Int, end: Int) {
        guard let doc = document else { return (0, 0) }
        let l = doc.line(ofByte: p)
        let start = doc.lineStartByte(l)
        return (start, start + doc.lineContentLength(l))
    }
    @objc override func moveToBeginningOfLine(_ sender: Any?) { accessibilityMove(.line, .beginning); move(to: lineBounds(head).start, extend: false) }
    @objc override func moveToEndOfLine(_ sender: Any?) { accessibilityMove(.line, .end); move(to: lineBounds(head).end, extend: false) }
    @objc override func moveToLeftEndOfLine(_ sender: Any?) { moveToBeginningOfLine(sender) }
    @objc override func moveToRightEndOfLine(_ sender: Any?) { moveToEndOfLine(sender) }
    @objc override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { accessibilityMove(.line, .beginning); move(to: lineBounds(head).start, extend: true) }
    @objc override func moveToEndOfLineAndModifySelection(_ sender: Any?) { accessibilityMove(.line, .end); move(to: lineBounds(head).end, extend: true) }
    @objc override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { moveToBeginningOfLineAndModifySelection(sender) }
    @objc override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { moveToEndOfLineAndModifySelection(sender) }
    /// Home e End: início e fim da linha (como nos editores de código; escolha reversível).
    @objc override func scrollToBeginningOfDocument(_ sender: Any?) { moveToBeginningOfLine(sender) }
    @objc override func scrollToEndOfDocument(_ sender: Any?) { moveToEndOfLine(sender) }
    @objc override func moveToBeginningOfDocument(_ sender: Any?) { accessibilityMove(.document, .beginning); move(to: 0, extend: false) }
    @objc override func moveToEndOfDocument(_ sender: Any?) { accessibilityMove(.document, .end); move(to: document?.byteLength ?? 0, extend: false) }
    @objc override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { accessibilityMove(.document, .beginning); move(to: 0, extend: true) }
    @objc override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { accessibilityMove(.document, .end); move(to: document?.byteLength ?? 0, extend: true) }

    private func vertical(_ delta: Int, extend: Bool) {
        guard let doc = document else { return }
        let s = doc.selection
        let from = extend || s.isEmpty ? s.head : (delta < 0 ? s.range.lowerBound : s.range.upperBound)
        let line = doc.line(ofByte: from)
        let target = line + delta
        if target < 0 { return move(to: 0, extend: extend) }
        if target >= doc.lineCount { return move(to: doc.byteLength, extend: extend) }
        if goalX == nil, let vl = doc.visibleLines(first: line, count: 1).first { goalX = xOffset(line: vl, offset: from - vl.startByte) }
        move(to: position(inLine: target, x: goalX ?? 0), extend: extend, keepGoal: true)
    }
    @objc override func moveUp(_ sender: Any?) { accessibilityMove(.line, .previous); vertical(-1, extend: false) }
    @objc override func moveDown(_ sender: Any?) { accessibilityMove(.line, .next); vertical(1, extend: false) }
    @objc override func moveUpAndModifySelection(_ sender: Any?) { accessibilityMove(.line, .previous); vertical(-1, extend: true) }
    @objc override func moveDownAndModifySelection(_ sender: Any?) { accessibilityMove(.line, .next); vertical(1, extend: true) }

    @objc override func selectAll(_ sender: Any?) {
        commitComposition()
        accessibilityMove(.all, .unknown)
        guard let doc = document else { return }
        applySelection(TextSelection(anchor: 0, head: doc.byteLength))
    }

    @objc override func deleteBackward(_ sender: Any?) {
        guard let doc = document else { return }
        let s = doc.selection
        s.isEmpty ? deleteKey(doc.positionLeft(of: s.head)..<s.head) : delete(s.range)
    }
    @objc override func deleteForward(_ sender: Any?) {
        guard let doc = document else { return }
        let s = doc.selection
        s.isEmpty ? deleteKey(s.head..<doc.positionRight(of: s.head)) : delete(s.range)
    }
    @objc override func deleteWordBackward(_ sender: Any?) {
        guard let doc = document else { return }
        let s = doc.selection
        s.isEmpty ? delete(doc.wordLeft(of: s.head)..<s.head) : delete(s.range)
    }
    @objc override func deleteWordForward(_ sender: Any?) {
        guard let doc = document else { return }
        let s = doc.selection
        s.isEmpty ? delete(s.head..<doc.wordRight(of: s.head)) : delete(s.range)
    }
    @objc override func deleteToBeginningOfLine(_ sender: Any?) {
        guard let doc = document else { return }
        let s = doc.selection
        s.isEmpty ? delete(lineBounds(s.head).start..<s.head) : delete(s.range)
    }
    /// Enter com indentação automática (D4; regras no núcleo, `indent.rs`): repete a
    /// indentação da linha e considera `{`, `[`, `(` e os fechamentos. Uma unidade de
    /// desfazer.
    @objc override func insertNewline(_ sender: Any?) {
        guard let d = document else { return }
        endTyping()
        if pendingAccessibilityEdit == nil { accessibilityEdit(.insert, d.newline) }
        didEdit(d.insertNewline())
    }
    @objc override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }
    /// Tab: com várias linhas selecionadas, indenta o bloco (decisão do fundador, D4);
    /// senão, como no E3, insere um tab no lugar da seleção.
    @objc override func insertTab(_ sender: Any?) {
        guard let d = document else { return }
        let lines = d.selectedLines
        if !d.selection.isEmpty, lines.count > 1 { indentBlock(outdent: false) } else { insert("\t") }
    }

    // MARK: Operações de linha (bloco 5): as linhas abrangidas pela seleção.

    /// ⌥⌘[: move as linhas uma linha para cima.
    @objc func moveLinesUp(_ sender: Any?) { lineOperation { $0.moveLines(up: true) } }
    /// ⌥⌘]: move as linhas uma linha para baixo.
    @objc func moveLinesDown(_ sender: Any?) { lineOperation { $0.moveLines(up: false) } }
    /// ⌘D: duplica as linhas logo abaixo; a seleção vai para a cópia.
    @objc func duplicateLines(_ sender: Any?) { lineOperation { $0.duplicateLines() } }
    /// ⇧⌘K: apaga as linhas.
    @objc func deleteLines(_ sender: Any?) { lineOperation { $0.deleteLines() } }

    private func lineOperation(_ op: (EditorDocument) -> EditChange?) {
        guard let d = document else { return }
        commitComposition()
        endTyping()
        guard let change = op(d) else { NSSound.beep(); return }
        didEdit(change)
        postSelectionChanged(extend: !d.selection.isEmpty)
    }

    /// ⇧Tab: desindenta as linhas abrangidas pela seleção (a do cursor, sem seleção).
    @objc override func insertBacktab(_ sender: Any?) { indentBlock(outdent: true) }

    /// Indenta ou desindenta as linhas da seleção, numa unidade de desfazer, no estilo do
    /// arquivo; a seleção passa a cobrir as linhas inteiras.
    func indentBlock(outdent: Bool) {
        guard let d = document else { return }
        commitComposition()
        endTyping()
        let changes = d.indentLines(d.selectedLines, outdent: outdent, style: d.detectIndentation())
        guard !changes.isEmpty else { return }
        didChange(changes)
        postSelectionChanged(extend: !d.selection.isEmpty)
    }

    // MARK: Área de transferência (lida só ao colar)

    @objc func copy(_ sender: Any?) {
        commitComposition()
        guard let doc = document, !doc.selection.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(doc.text(byteRange: doc.selection.range), forType: .string)
    }

    @objc func cut(_ sender: Any?) {
        commitComposition()
        guard let doc = document, !doc.selection.isEmpty else { return }
        copy(sender)
        accessibilityEdit(.cut, doc.text(byteRange: doc.selection.range))
        delete(doc.selection.range)
    }

    @objc func paste(_ sender: Any?) {
        commitComposition()
        // Lê os bytes UTF-8 da área de transferência e cria uma String nativa: a String
        // emprestada do Foundation (UTF-16) é lenta para converter em UTF-8 na fronteira
        // (medido no E4: ~0,75 s para 31 MiB).
        let text: String
        if let data = pasteboard.data(forType: .string) {
            text = String(decoding: data, as: UTF8.self)
        } else if let s = pasteboard.string(forType: .string) {
            text = s
        } else {
            return
        }
        guard !text.isEmpty else { return }
        accessibilityEdit(.paste, text)
        insert(text)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let doc = document else { return }
        // Durante a composição, o método de entrada pode tratar o clique (por exemplo,
        // dentro do texto marcado); senão, o clique confirma o texto marcado.
        if isComposing {
            if inputContext?.handleEvent(event) == true { return }
            commitComposition()
        }
        window?.makeFirstResponder(self)
        let p = position(at: convert(event.locationInWindow, from: nil))
        if event.modifierFlags.contains(.shift) {
            applySelection(TextSelection(anchor: doc.selection.anchor, head: p))
        } else if event.clickCount == 2 {
            let w = doc.wordRange(at: p)
            applySelection(TextSelection(anchor: w.lowerBound, head: w.upperBound))
        } else {
            applySelection(.caret(p))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let doc = document else { return }
        autoscroll(with: event)
        let p = position(at: convert(event.locationInWindow, from: nil))
        applySelection(TextSelection(anchor: doc.selection.anchor, head: p))
    }

    override func resetCursorRects() {
        addCursorRect(NSRect(x: gutterWidth, y: 0, width: max(0, bounds.width - gutterWidth), height: bounds.height), cursor: .iBeam)
    }
}

extension TextViewport: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): return document.map { !$0.selection.isEmpty } ?? false
        // Só os tipos oferecidos, nunca o conteúdo: a área de transferência é lida
        // apenas ao colar (privacidade).
        case #selector(paste(_:)): return document != nil && pasteboard.availableType(from: [.string]) != nil
        case #selector(selectAll(_:)): return document != nil
        case #selector(undo(_:)): return document?.canUndo ?? false
        case #selector(redo(_:)): return document?.canRedo ?? false
        default: return true
        }
    }
}
