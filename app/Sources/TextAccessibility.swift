// Acessibilidade da superfície de texto (bloco 3, E7; requisito R6 do ADR 0003).
//
// - A view é uma área de texto editável para o VoiceOver: cursor e seleção reais
//   (leitura e escrita), texto selecionado, linha do cursor, caractere (grafema) por
//   índice e por ponto, limites na tela com precisão de caractere (também em linhas
//   longas, pelos segmentos) e notificações de valor e de seleção alterados.
// - Tudo é consultado ao núcleo sob demanda, sem montar o documento inteiro como texto
//   (decisão do bloco 2, RENDERING.md §6): o `AXValue` é o texto visível; o restante
//   vem por intervalo (`AXStringForRange`, `AXRangeForLine`…).
// - Índices em UTF-16 do documento. O texto marcado do método de entrada não faz parte
//   do documento até ser confirmado e não aparece aqui.
// - As notificações levam as informações de movimento e de edição que o NSTextView e o
//   WebKit enviam ao VoiceOver (granularidade, direção, tipo de edição e texto), para
//   ele falar o caractere, a palavra ou a linha certos e ecoar o que foi digitado. Essas
//   chaves não têm constante pública no AppKit; são usadas pelo nome.

import AppKit

/// Como a seleção se moveu (para o VoiceOver).
struct AccessibilityMove {
    enum Granularity: Int { case unknown = 0, character = 1, word = 2, line = 3, document = 7, all = 8 }
    enum Direction: Int { case unknown = 0, beginning = 1, end = 2, previous = 3, next = 4, discontiguous = 5 }
    var granularity: Granularity
    var direction: Direction
}

/// Edição pendente de anúncio.
struct AccessibilityEdit {
    enum Kind: Int { case unknown = 0, delete = 1, insert = 2, typing = 3, cut = 5, paste = 6 }
    var kind: Kind
    var text: String
}

private enum AXKey {
    static let stateChangeType = "AXTextStateChangeType"
    static let direction = "AXTextSelectionDirection"
    static let granularity = "AXTextSelectionGranularity"
    static let changeValues = "AXTextChangeValues"
    static let editType = "AXTextEditType"
    static let changeValue = "AXTextChangeValue"
    // Valores de AXTextStateChangeType.
    static let edit = 1, selectionMove = 2, selectionExtend = 3
}

extension TextViewport {
    // MARK: Notificações

    /// O próximo movimento da seleção é desta granularidade e direção.
    func accessibilityMove(_ g: AccessibilityMove.Granularity, _ d: AccessibilityMove.Direction) {
        pendingAccessibilityMove = AccessibilityMove(granularity: g, direction: d)
    }

    /// A próxima edição é deste tipo (o texto vai no anúncio, até um limite).
    func accessibilityEdit(_ kind: AccessibilityEdit.Kind, _ text: String) {
        pendingAccessibilityEdit = AccessibilityEdit(kind: kind, text: text.utf16.count <= 4096 ? text : "")
    }

    private func post(_ n: NSAccessibility.Notification, _ info: [String: Any]) {
        accessibilityLog?(n, info)
        NSAccessibility.post(element: self, notification: n, userInfo: info.isEmpty ? nil : info.reduce(into: [NSAccessibility.NotificationUserInfoKey: Any]()) { $0[NSAccessibility.NotificationUserInfoKey(rawValue: $1.key)] = $1.value })
    }

    /// Depois de mover a seleção.
    func postSelectionChanged(extend: Bool) {
        let move = pendingAccessibilityMove ?? AccessibilityMove(granularity: .unknown, direction: .discontiguous)
        pendingAccessibilityMove = nil
        post(.selectedTextChanged, [
            AXKey.stateChangeType: extend ? AXKey.selectionExtend : AXKey.selectionMove,
            AXKey.direction: move.direction.rawValue,
            AXKey.granularity: move.granularity.rawValue,
        ])
    }

    /// Depois de uma edição: valor e seleção mudaram.
    func postValueChanged() {
        let edit = pendingAccessibilityEdit ?? AccessibilityEdit(kind: .unknown, text: "")
        pendingAccessibilityEdit = nil
        post(.valueChanged, [
            AXKey.stateChangeType: AXKey.edit,
            AXKey.changeValues: [[AXKey.editType: edit.kind.rawValue, AXKey.changeValue: edit.text]],
        ])
        post(.selectedTextChanged, [AXKey.stateChangeType: AXKey.edit])
    }

    // MARK: Caracteres (grafemas)

    /// Intervalo UTF-16 do `Character` que contém o índice `i`. Calculado numa janela de
    /// texto em volta do índice (desde o início da linha, se ele estiver perto), para não
    /// ler a linha inteira de uma linha longa.
    func characterRange(atUTF16 i: Int) -> NSRange {
        guard let doc = document else { return NSRange(location: 0, length: 0) }
        let n = doc.utf16Length
        guard n > 0 else { return NSRange(location: 0, length: 0) }
        let idx = max(0, min(i, n - 1))
        let lineStart = doc.lineUTF16Start(doc.line(forUTF16: idx)) ?? 0
        let window = 512
        let from = max(lineStart, idx - window)
        let to = min(n, idx + window)
        let text = doc.text(utf16Range: NSRange(location: from, length: to - from))
        var u = from
        for ch in text {
            let len = ch.utf16.count
            if idx < u + len { return NSRange(location: u, length: len) }
            u += len
        }
        return NSRange(location: idx, length: 1)
    }

    /// Ajusta um índice UTF-16 para o início do `Character` que o contém.
    private func characterStart(_ i: Int) -> Int {
        guard let doc = document, i > 0, i < doc.utf16Length else { return max(0, min(i, document?.utf16Length ?? 0)) }
        return characterRange(atUTF16: i).location
    }

    // MARK: Geometria

    /// Retângulo (coordenadas da view) de um intervalo de bytes dentro de uma linha.
    private func rowRect(line: Int, from a: Int, to b: Int) -> NSRect? {
        guard let doc = document, let vl = doc.visibleLines(first: line, count: 1).first else { return nil }
        let lo = max(0, min(a, vl.byteLength)), hi = max(lo, min(b, vl.byteLength))
        let x1 = xOffset(line: vl, offset: lo), x2 = xOffset(line: vl, offset: hi)
        let ox0 = gutterWidth + textInset - frame.minX
        return NSRect(x: ox0 + min(x1, x2), y: CGFloat(line) * lineHeight - frame.minY, width: abs(x2 - x1), height: lineHeight)
    }
}

// MARK: - Protocolo de acessibilidade (área de texto)

extension TextViewport {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityRoleDescription() -> String? { NSAccessibility.Role.textArea.description(with: nil) }
    override func accessibilityLabel() -> String? { "Texto do documento" }
    override func isAccessibilityEnabled() -> Bool { true }

    override func accessibilityNumberOfCharacters() -> Int { document?.utf16Length ?? 0 }

    private var visibleLineRange: ClosedRange<Int>? {
        guard let doc = document, doc.lineCount > 0 else { return nil }
        let first = max(0, Int(floor(frame.minY / lineHeight)))
        let last = min(doc.lineCount - 1, Int(ceil(frame.maxY / lineHeight)))
        return first <= last ? first...last : nil
    }

    override func accessibilityVisibleCharacterRange() -> NSRange {
        guard let doc = document, let lines = visibleLineRange, let start = doc.lineUTF16Start(lines.lowerBound) else { return NSRange(location: 0, length: 0) }
        let end = doc.lineUTF16Start(lines.upperBound + 1) ?? doc.utf16Length
        return NSRange(location: start, length: end - start)
    }

    /// Só o texto visível: o documento inteiro nunca é montado como texto (bloco 2).
    override func accessibilityValue() -> Any? {
        accessibilityString(for: accessibilityVisibleCharacterRange())
    }

    // Cursor e seleção.

    override func accessibilitySelectedTextRange() -> NSRange {
        guard let doc = document else { return NSRange(location: 0, length: 0) }
        let r = doc.selection.range
        let a = doc.utf16(ofByte: r.lowerBound)
        return NSRange(location: a, length: doc.utf16(ofByte: r.upperBound) - a)
    }

    /// Posiciona o cursor ou a seleção (VoiceOver, controle por voz). Os extremos vão
    /// para limites de `Character`.
    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        guard let doc = document, range.location != NSNotFound else { return }
        commitComposition()
        let n = doc.utf16Length
        let lo = characterStart(max(0, min(range.location, n)))
        var hi = max(lo, min(NSMaxRange(range), n))
        if hi > lo && hi < n {
            let c = characterRange(atUTF16: hi)
            if c.location < hi { hi = NSMaxRange(c) } // não corta um Character
        }
        applySelection(TextSelection(anchor: doc.byte(ofUTF16: lo), head: doc.byte(ofUTF16: hi)))
    }

    override func accessibilitySelectedText() -> String? {
        guard let doc = document else { return nil }
        return doc.selection.isEmpty ? "" : doc.text(byteRange: doc.selection.range)
    }

    /// Substitui a seleção (uma unidade de desfazer).
    override func setAccessibilitySelectedText(_ text: String?) {
        guard document != nil else { return }
        commitComposition()
        accessibilityEdit(.insert, text ?? "")
        insert(text ?? "")
    }

    override func accessibilitySelectedTextRanges() -> [NSValue]? {
        [NSValue(range: accessibilitySelectedTextRange())]
    }

    override func accessibilityInsertionPointLineNumber() -> Int {
        guard let doc = document else { return 0 }
        return doc.line(ofByte: doc.selection.head)
    }

    // Linhas e texto.

    override func accessibilityLine(for index: Int) -> Int { document?.line(forUTF16: index) ?? 0 }

    /// Intervalo da linha, com o terminador (como no `NSTextView`).
    override func accessibilityRange(forLine line: Int) -> NSRange {
        guard let doc = document, let start = doc.lineUTF16Start(line) else { return NSRange(location: NSNotFound, length: 0) }
        let end = doc.lineUTF16Start(line + 1) ?? doc.utf16Length
        return NSRange(location: start, length: end - start)
    }

    override func accessibilityString(for range: NSRange) -> String? {
        document?.text(utf16Range: range)
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        accessibilityString(for: range).map { NSAttributedString(string: $0, attributes: [.font: font]) }
    }

    /// Caractere (grafema) que contém o índice: o VoiceOver anda e lê por ele.
    override func accessibilityRange(for index: Int) -> NSRange {
        characterRange(atUTF16: index)
    }

    /// Caractere sob um ponto da tela: o que contém o ponto (a posição de cursor mais
    /// próxima pode ser o fim dele).
    override func accessibilityRange(for point: NSPoint) -> NSRange {
        guard let doc = document, let window else { return NSRange(location: NSNotFound, length: 0) }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let p = position(at: local)
        let line = doc.line(ofByte: p)
        guard let vl = doc.visibleLines(first: line, count: 1).first else { return NSRange(location: NSNotFound, length: 0) }
        let x = local.x - (gutterWidth + textInset) + frame.minX
        var u = doc.utf16(ofByte: p)
        if p > vl.startByte && x < xOffset(line: vl, offset: p - vl.startByte) { u -= 1 } // o ponto está antes do cursor: caractere anterior
        return characterRange(atUTF16: u)
    }

    /// Um só estilo no documento (sem destaque de sintaxe ainda).
    override func accessibilityStyleRange(for index: Int) -> NSRange {
        NSRange(location: 0, length: accessibilityNumberOfCharacters())
    }

    /// Retângulo na tela do intervalo, com precisão de caractere. Em várias linhas, a
    /// união das partes de cada linha.
    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let doc = document, let window, range.location != NSNotFound else { return .zero }
        let n = doc.utf16Length
        let lo = max(0, min(range.location, n)), hi = max(lo, min(NSMaxRange(range), n))
        let a = doc.byte(ofUTF16: lo), b = doc.byte(ofUTF16: hi)
        let first = doc.line(ofByte: a), last = doc.line(ofByte: b)
        var rect: NSRect?
        func add(_ r: NSRect?) { if let r { rect = rect.map { $0.union(r) } ?? r } }
        let firstStart = doc.lineStartByte(first)
        if first == last {
            add(rowRect(line: first, from: a - firstStart, to: b - firstStart))
        } else {
            add(rowRect(line: first, from: a - firstStart, to: .max))
            if last > first + 1 {
                // Linhas do meio: a largura toda da área de texto.
                add(NSRect(x: gutterWidth, y: CGFloat(first + 1) * lineHeight - frame.minY, width: max(0, bounds.width - gutterWidth), height: CGFloat(last - first - 1) * lineHeight))
            }
            let lastStart = doc.lineStartByte(last)
            add(rowRect(line: last, from: 0, to: b - lastStart))
        }
        guard let r = rect else { return .zero }
        return window.convertToScreen(convert(r, to: nil))
    }
}
