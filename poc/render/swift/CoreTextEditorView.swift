// PoC-1, abordagem B — Core Text com viewport próprio.
//
// Código descartável. Estrutura:
// - `CoreTextEditor` monta um NSScrollView cujo documentView é um "espaçador"
//   com a altura total do documento. Ele não desenha nada.
// - `CoreTextEditorView` é uma view do tamanho da área visível, reposicionada
//   a cada rolagem. Assim nenhuma camada (CALayer) tem o tamanho do documento
//   inteiro, e só as linhas visíveis são desenhadas.
// - O texto vem do núcleo Rust (ADR 0001/0002). A view guarda apenas um cache
//   de CTLine por linha visível.
//
// Limitações deliberadas da PoC: altura de linha fixa, sem quebra de linha
// visual, sem rolagem horizontal, sem seleção (só cursor).

import AppKit
import CoreText

@MainActor
enum EditorTheme {
    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let lineHeight: CGFloat = 18
    static let gutterWidth: CGFloat = 64
    static let textInset: CGFloat = 8
    static let background = NSColor.textBackgroundColor
    static let foreground = NSColor.textColor
    static let lineNumber = NSColor.secondaryLabelColor
    static let caret = NSColor.controlAccentColor

    static func color(forStyle style: UInt8) -> NSColor {
        switch style {
        case 1: return .systemPink        // palavra-chave
        case 2: return .systemGreen       // string
        case 3: return .secondaryLabelColor // comentário
        case 4: return .systemOrange      // número
        default: return foreground
        }
    }
}

@MainActor
final class CoreTextEditor {
    let scrollView = NSScrollView()
    let editorView: CoreTextEditorView
    private let spacer = FlippedView()

    init(document: EditorDocument) {
        editorView = CoreTextEditorView(document: document)
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = EditorTheme.background
        scrollView.documentView = spacer
        spacer.addSubview(editorView)
        editorView.onDocumentHeightChange = { [weak self] in self?.updateDocumentHeight() }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.followVisibleRect() }
        }
        NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scrollView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDocumentHeight()
                self?.followVisibleRect()
            }
        }
        updateDocumentHeight()
    }

    func updateDocumentHeight() {
        let height = CGFloat(editorView.document.lineCount()) * EditorTheme.lineHeight + EditorTheme.lineHeight
        spacer.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: max(height, scrollView.contentSize.height))
        followVisibleRect()
    }

    /// A view de edição acompanha a área visível do espaçador.
    func followVisibleRect() {
        let visible = scrollView.contentView.bounds
        if editorView.frame != visible {
            editorView.frame = visible
        }
        editorView.needsDisplay = true
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class CoreTextEditorView: NSView, @preconcurrency NSTextInputClient {
    let document: EditorDocument
    var onDocumentHeightChange: (() -> Void)?

    /// Posição do cursor em UTF-16 no documento (a unidade do AppKit).
    private(set) var caretOffset = 0
    private var caretLine = 0
    private var caretColumn = 0

    /// Texto em composição do método de entrada. Fica fora do documento até
    /// ser confirmado, e é desenhado sobreposto na posição do cursor.
    /// Âncora da seleção: a outra ponta, oposta ao cursor. `nil` = sem seleção.
    private var selectionAnchor: Int?

    /// Seleção em UTF-16, sempre com início ≤ fim. Vazia quando não há seleção.
    var selection: NSRange {
        guard let selectionAnchor, selectionAnchor != caretOffset else { return NSRange(location: caretOffset, length: 0) }
        let start = min(selectionAnchor, caretOffset)
        return NSRange(location: start, length: max(selectionAnchor, caretOffset) - start)
    }

    private var markedText: String?
    private var markedSelection = NSRange(location: 0, length: 0)

    /// Cache de CTLine por linha absoluta. Invalida a linha editada; edições
    /// que mudam a quantidade de linhas invalidam tudo.
    private var lineCache: [Int: CTLine] = [:]
    private var lineNumberCache: [Int: CTLine] = [:]
    var lineCacheEnabled = true

    /// Medição: duração do último `draw(_:)`, lida pelo harness.
    private(set) var lastDrawDurationNanoseconds: UInt64 = 0
    private(set) var drawCount = 0

    init(document: EditorDocument) {
        self.document = document
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        updateCaretPosition()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    // MARK: Geometria

    private var firstVisibleLine: Int { max(0, Int(frame.minY / EditorTheme.lineHeight)) }
    private var visibleLineCount: Int { Int(ceil(bounds.height / EditorTheme.lineHeight)) + 1 }

    /// Topo da linha em coordenadas desta view (que acompanha o viewport).
    private func top(ofLine line: Int) -> CGFloat {
        CGFloat(line) * EditorTheme.lineHeight - frame.minY
    }

    private var textOriginX: CGFloat { EditorTheme.gutterWidth + EditorTheme.textInset }

    // MARK: Desenho

    override func draw(_ dirtyRect: NSRect) {
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            lastDrawDurationNanoseconds = DispatchTime.now().uptimeNanoseconds - start
            drawCount += 1
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(EditorTheme.background.cgColor)
        context.fill(bounds)

        let firstLine = firstVisibleLine
        let lastLine = min(firstLine + visibleLineCount, Int(document.lineCount()))
        guard firstLine < lastLine else { return }
        if !lineCacheEnabled { lineCache.removeAll(keepingCapacity: true) }
        fillLineCache(lines: firstLine..<lastLine)
        evictLineCache(keeping: firstLine..<lastLine)

        // Em uma view com origem no topo, o Core Text precisa de uma matriz invertida.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        // Centraliza a altura tipográfica (ascender − descender) na altura fixa da linha.
        let font = EditorTheme.font
        let baselineOffset = (EditorTheme.lineHeight - (font.ascender - font.descender)) / 2 + font.ascender
        drawSelection(in: context, lines: firstLine..<lastLine)
        for line in firstLine..<lastLine {
            let baseline = top(ofLine: line) + baselineOffset
            if let number = lineNumberLine(line) {
                let width = CTLineGetTypographicBounds(number, nil, nil, nil)
                context.textPosition = CGPoint(x: EditorTheme.gutterWidth - 8 - width, y: baseline)
                CTLineDraw(number, context)
            }
            let ctLine = (line == caretLine && markedText != nil) ? markedLine() : lineCache[line]
            if let ctLine {
                context.textPosition = CGPoint(x: textOriginX, y: baseline)
                CTLineDraw(ctLine, context)
            }
        }
        drawCaret(in: context)
    }

    /// Fundo da seleção, desenhado antes do texto.
    private func drawSelection(in context: CGContext, lines: Range<Int>) {
        let selection = self.selection
        guard selection.length > 0 else { return }
        let firstLine = Int(document.lineOfUtf16Offset(utf16Offset: UInt64(selection.location)))
        let lastLine = Int(document.lineOfUtf16Offset(utf16Offset: UInt64(NSMaxRange(selection))))
        context.setFillColor(NSColor.selectedTextBackgroundColor.cgColor)
        for line in max(firstLine, lines.lowerBound)..<min(lastLine + 1, lines.upperBound) {
            let lineStart = Int(document.utf16OffsetOfLine(line: UInt64(line)))
            let lineLength = Int(document.lineUtf16Length(line: UInt64(line)))
            guard let ctLine = lineCache[line] ?? cachedLine(line) else { continue }
            let startColumn = max(0, selection.location - lineStart)
            let endColumn = min(lineLength, NSMaxRange(selection) - lineStart)
            let startX = textOriginX + CTLineGetOffsetForStringIndex(ctLine, startColumn, nil)
            // Linhas que continuam na seleção vão até a borda, como no AppKit.
            let endX = line < lastLine ? bounds.maxX : textOriginX + CTLineGetOffsetForStringIndex(ctLine, endColumn, nil)
            context.fill(CGRect(x: startX, y: top(ofLine: line), width: max(endX - startX, 0), height: EditorTheme.lineHeight))
        }
    }

    private func drawCaret(in context: CGContext) {
        guard caretLine >= firstVisibleLine, caretLine < firstVisibleLine + visibleLineCount else { return }
        let x = caretX()
        context.setFillColor(EditorTheme.caret.cgColor)
        context.fill(CGRect(x: x, y: top(ofLine: caretLine) + 1, width: 2, height: EditorTheme.lineHeight - 2))
    }

    private func caretX() -> CGFloat {
        let column = caretColumn + (markedText != nil ? markedSelection.location : 0)
        guard let ctLine = (markedText != nil ? markedLine() : lineCache[caretLine]) ?? cachedLine(caretLine) else {
            return textOriginX
        }
        return textOriginX + CTLineGetOffsetForStringIndex(ctLine, column, nil)
    }

    private func cachedLine(_ line: Int) -> CTLine? {
        fillLineCache(lines: line..<(line + 1))
        return lineCache[line]
    }

    /// Busca no núcleo só as linhas que faltam no cache, numa única chamada.
    private func fillLineCache(lines: Range<Int>) {
        let missing = lines.filter { lineCache[$0] == nil }
        guard let first = missing.first, let last = missing.last else { return }
        let viewport = document.viewport(firstLine: UInt64(first), lineCount: UInt64(last - first + 1))
        let lineTexts = Self.unpackLines(viewport)
        var attributed = lineTexts.map { text in
            NSMutableAttributedString(string: text, attributes: [.font: EditorTheme.font, .foregroundColor: EditorTheme.foreground])
        }
        Self.forEachSpan(viewport) { lineIndex, start, length, style in
            guard lineIndex < attributed.count else { return }
            attributed[lineIndex].addAttribute(.foregroundColor, value: EditorTheme.color(forStyle: style), range: NSRange(location: start, length: length))
        }
        for (index, string) in attributed.enumerated() where lineCache[first + index] == nil {
            lineCache[first + index] = CTLineCreateWithAttributedString(string)
        }
        attributed.removeAll()
    }

    private func evictLineCache(keeping visible: Range<Int>) {
        // Mantém uma margem de uma tela acima e abaixo, para rolagem suave.
        let margin = visible.count
        let keep = (visible.lowerBound - margin)..<(visible.upperBound + margin)
        if lineCache.count > keep.count * 2 {
            lineCache = lineCache.filter { keep.contains($0.key) }
            lineNumberCache = lineNumberCache.filter { keep.contains($0.key) }
        }
    }

    private func lineNumberLine(_ line: Int) -> CTLine? {
        if let cached = lineNumberCache[line] { return cached }
        let string = NSAttributedString(string: String(line + 1), attributes: [
            .font: EditorTheme.font, .foregroundColor: EditorTheme.lineNumber,
        ])
        let ctLine = CTLineCreateWithAttributedString(string)
        lineNumberCache[line] = ctLine
        return ctLine
    }

    /// Linha do cursor com o texto em composição inserido e sublinhado.
    private func markedLine() -> CTLine? {
        guard let markedText else { return nil }
        let lineStart = Int(document.utf16OffsetOfLine(line: UInt64(caretLine)))
        let lineLength = Int(document.lineUtf16Length(line: UInt64(caretLine)))
        let lineText = (try? document.textInUtf16Range(start: UInt64(lineStart), end: UInt64(lineStart + lineLength))) ?? ""
        let nsLine = lineText as NSString
        let composed = NSMutableAttributedString(
            string: nsLine.substring(to: caretColumn) + markedText + nsLine.substring(from: caretColumn),
            attributes: [.font: EditorTheme.font, .foregroundColor: EditorTheme.foreground]
        )
        composed.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                              range: NSRange(location: caretColumn, length: (markedText as NSString).length))
        return CTLineCreateWithAttributedString(composed)
    }

    // MARK: Leitura do formato empacotado (ADR 0002)

    static func unpackLines(_ viewport: PackedViewport) -> [String] {
        var text = viewport.text
        return text.withUTF8 { bytes in
            viewport.packed.withUnsafeBytes { packed in
                (0..<Int(viewport.lineCount)).map { index in
                    let start = Int(packed.loadUnaligned(fromByteOffset: index * 8, as: UInt32.self))
                    let length = Int(packed.loadUnaligned(fromByteOffset: index * 8 + 4, as: UInt32.self))
                    return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<(start + length)]), as: UTF8.self)
                }
            }
        }
    }

    static func forEachSpan(_ viewport: PackedViewport, _ body: (Int, Int, Int, UInt8) -> Void) {
        viewport.packed.withUnsafeBytes { packed in
            let base = Int(viewport.lineCount) * 8
            for index in 0..<Int(viewport.spanCount) {
                let offset = base + index * 13
                body(
                    Int(packed.loadUnaligned(fromByteOffset: offset, as: UInt32.self)),
                    Int(packed.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)),
                    Int(packed.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self)),
                    packed.load(fromByteOffset: offset + 12, as: UInt8.self)
                )
            }
        }
    }

    // MARK: Edição

    private func updateCaretPosition() {
        caretLine = Int(document.lineOfUtf16Offset(utf16Offset: UInt64(caretOffset)))
        caretColumn = caretOffset - Int(document.utf16OffsetOfLine(line: UInt64(caretLine)))
    }

    func moveCaret(toUTF16Offset offset: Int, extendingSelection: Bool = false) {
        if extendingSelection {
            selectionAnchor = selectionAnchor ?? caretOffset
        } else {
            selectionAnchor = nil
        }
        caretOffset = max(0, min(offset, Int(document.utf16Length())))
        updateCaretPosition()
        scrollCaretToVisible()
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }

    func moveCaret(toLine line: Int, column: Int, extendingSelection: Bool = false) {
        let line = max(0, min(line, Int(document.lineCount()) - 1))
        let length = Int(document.lineUtf16Length(line: UInt64(line)))
        moveCaret(toUTF16Offset: Int(document.utf16OffsetOfLine(line: UInt64(line))) + min(column, length),
                  extendingSelection: extendingSelection)
    }

    private func replace(_ range: NSRange, with text: String) {
        let lineCountBefore = document.lineCount()
        let affectedLine = caretLine
        guard (try? document.replaceUtf16(start: UInt64(range.location), end: UInt64(NSMaxRange(range)), text: text)) != nil else {
            NSSound.beep()
            return
        }
        if document.lineCount() != lineCountBefore {
            lineCache.removeAll(keepingCapacity: true)
            lineNumberCache.removeAll(keepingCapacity: true)
            onDocumentHeightChange?()
        } else {
            lineCache[affectedLine] = nil
        }
        selectionAnchor = nil
        caretOffset = range.location + (text as NSString).length
        updateCaretPosition()
        scrollCaretToVisible()
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private func scrollCaretToVisible() {
        guard let spacer = superview else { return }
        let caretRect = NSRect(x: 0, y: CGFloat(caretLine) * EditorTheme.lineHeight, width: 1, height: EditorTheme.lineHeight)
        spacer.scrollToVisible(caretRect)
    }

    /// Texto da linha do cursor (para mover e apagar por grafema).
    private func caretLineText() -> NSString {
        let start = UInt64(caretOffset - caretColumn)
        let length = document.lineUtf16Length(line: UInt64(caretLine))
        return ((try? document.textInUtf16Range(start: start, end: start + length)) ?? "") as NSString
    }

    // MARK: Teclado

    override func keyDown(with event: NSEvent) {
        // Passa pelo método de entrada (IME, teclas mortas, "pressione e segure").
        if inputContext?.handleEvent(event) != true {
            interpretKeyEvents([event])
        }
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(deleteBackward(_:)): deleteBackward(nil)
        case #selector(insertNewline(_:)): insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        case #selector(insertTab(_:)): insertText("    ", replacementRange: NSRange(location: NSNotFound, length: 0))
        case #selector(moveLeft(_:)): moveLeft(nil)
        case #selector(moveRight(_:)): moveRight(nil)
        case #selector(moveUp(_:)): moveCaret(toLine: caretLine - 1, column: caretColumn)
        case #selector(moveDown(_:)): moveCaret(toLine: caretLine + 1, column: caretColumn)
        case #selector(moveLeftAndModifySelection(_:)): moveLeft(extendingSelection: true)
        case #selector(moveRightAndModifySelection(_:)): moveRight(extendingSelection: true)
        case #selector(moveUpAndModifySelection(_:)): moveCaret(toLine: caretLine - 1, column: caretColumn, extendingSelection: true)
        case #selector(moveDownAndModifySelection(_:)): moveCaret(toLine: caretLine + 1, column: caretColumn, extendingSelection: true)
        default: break
        }
    }

    override func selectAll(_ sender: Any?) {
        moveCaret(toUTF16Offset: 0)
        moveCaret(toUTF16Offset: Int(document.utf16Length()), extendingSelection: true)
    }

    override func deleteBackward(_ sender: Any?) {
        if selection.length > 0 {
            replace(selection, with: "")
            return
        }
        guard caretOffset > 0 else { return }
        if caretColumn == 0 {
            replace(NSRange(location: caretOffset - 1, length: 1), with: "")
            return
        }
        // Apaga o grafema inteiro (emoji com ZWJ, bandeira, letra acentuada).
        let grapheme = caretLineText().rangeOfComposedCharacterSequence(at: caretColumn - 1)
        let start = caretOffset - caretColumn + grapheme.location
        replace(NSRange(location: start, length: caretOffset - start), with: "")
    }

    override func moveLeft(_ sender: Any?) {
        // Com seleção, a seta recolhe para o início dela, como no AppKit.
        if selection.length > 0 { moveCaret(toUTF16Offset: selection.location); return }
        moveLeft(extendingSelection: false)
    }

    override func moveRight(_ sender: Any?) {
        if selection.length > 0 { moveCaret(toUTF16Offset: NSMaxRange(selection)); return }
        moveRight(extendingSelection: false)
    }

    private func moveLeft(extendingSelection: Bool) {
        if caretColumn == 0 { moveCaret(toUTF16Offset: caretOffset - 1, extendingSelection: extendingSelection); return }
        let grapheme = caretLineText().rangeOfComposedCharacterSequence(at: caretColumn - 1)
        moveCaret(toUTF16Offset: caretOffset - caretColumn + grapheme.location, extendingSelection: extendingSelection)
    }

    private func moveRight(extendingSelection: Bool) {
        let line = caretLineText()
        if caretColumn >= line.length { moveCaret(toUTF16Offset: caretOffset + 1, extendingSelection: extendingSelection); return }
        let grapheme = line.rangeOfComposedCharacterSequence(at: caretColumn)
        moveCaret(toUTF16Offset: caretOffset - caretColumn + NSMaxRange(grapheme), extendingSelection: extendingSelection)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        moveCaret(toUTF16Offset: utf16Offset(atViewPoint: point))
    }

    private func utf16Offset(atViewPoint point: NSPoint) -> Int {
        let line = max(0, min(Int((point.y + frame.minY) / EditorTheme.lineHeight), Int(document.lineCount()) - 1))
        let lineStart = Int(document.utf16OffsetOfLine(line: UInt64(line)))
        guard let ctLine = cachedLine(line) else { return lineStart }
        let index = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: point.x - textOriginX, y: 0))
        return lineStart + max(0, index)
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        markedText = nil
        // Sem intervalo explícito, o texto substitui a seleção (vazia = só o cursor).
        let range = replacementRange.location == NSNotFound ? selection : replacementRange
        replace(range, with: text)
        inputContext?.invalidateCharacterCoordinates()
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        if replacementRange.location != NSNotFound, replacementRange.length > 0 {
            replace(replacementRange, with: "")
        } else if selection.length > 0 {
            // A composição substitui a seleção, como no NSTextView.
            replace(selection, with: "")
        }
        markedText = text.isEmpty ? nil : text
        markedSelection = selectedRange
        needsDisplay = true
    }

    func unmarkText() {
        guard let markedText else { return }
        self.markedText = nil
        replace(NSRange(location: caretOffset, length: 0), with: markedText)
    }

    func selectedRange() -> NSRange {
        if markedText != nil {
            return NSRange(location: caretOffset + markedSelection.location, length: markedSelection.length)
        }
        return selection
    }

    func markedRange() -> NSRange {
        guard let markedText else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: caretOffset, length: (markedText as NSString).length)
    }

    func hasMarkedText() -> Bool { markedText != nil }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let length = Int(document.utf16Length())
        let start = min(range.location, length)
        let end = min(NSMaxRange(range), length)
        actualRange?.pointee = NSRange(location: start, length: end - start)
        guard let text = try? document.textInUtf16Range(start: UInt64(start), end: UInt64(end)) else { return nil }
        return NSAttributedString(string: text, attributes: [.font: EditorTheme.font])
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [.underlineStyle] }

    /// Onde o sistema posiciona a janela de candidatos do método de entrada.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        let line = Int(document.lineOfUtf16Offset(utf16Offset: UInt64(range.location)))
        let column = range.location - Int(document.utf16OffsetOfLine(line: UInt64(line)))
        let x: CGFloat
        if let ctLine = (line == caretLine && markedText != nil ? markedLine() : cachedLine(line)) {
            x = textOriginX + CTLineGetOffsetForStringIndex(ctLine, column, nil)
        } else {
            x = textOriginX
        }
        let rect = NSRect(x: x, y: top(ofLine: line), width: 1, height: EditorTheme.lineHeight)
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        let windowPoint = window.convertPoint(fromScreen: point)
        return utf16Offset(atViewPoint: convert(windowPoint, from: nil))
    }

    // MARK: Acessibilidade (VoiceOver)

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityRoleDescription() -> String? { NSAccessibility.Role.textArea.description(with: nil) }
    override func accessibilityLabel() -> String? { "Editor" }

    /// O protocolo pede o texto inteiro. Em documentos grandes isso é caro;
    /// a PoC mede esse custo em vez de esconder o problema.
    override func accessibilityValue() -> Any? {
        try? document.textInUtf16Range(start: 0, end: document.utf16Length())
    }

    override func accessibilityNumberOfCharacters() -> Int { Int(document.utf16Length()) }
    override func accessibilitySelectedText() -> String? {
        selection.length > 0 ? accessibilityString(for: selection) : ""
    }
    override func accessibilitySelectedTextRange() -> NSRange { selection }
    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        moveCaret(toUTF16Offset: range.location)
        if range.length > 0 { moveCaret(toUTF16Offset: NSMaxRange(range), extendingSelection: true) }
    }
    override func accessibilityInsertionPointLineNumber() -> Int { caretLine }

    override func accessibilityVisibleCharacterRange() -> NSRange {
        let first = firstVisibleLine
        let last = min(first + visibleLineCount, Int(document.lineCount()) - 1)
        let start = Int(document.utf16OffsetOfLine(line: UInt64(first)))
        let end = Int(document.utf16OffsetOfLine(line: UInt64(last))) + Int(document.lineUtf16Length(line: UInt64(last)))
        return NSRange(location: start, length: end - start)
    }

    override func accessibilityLine(for index: Int) -> Int {
        Int(document.lineOfUtf16Offset(utf16Offset: UInt64(max(0, index))))
    }

    override func accessibilityRange(forLine line: Int) -> NSRange {
        let start = Int(document.utf16OffsetOfLine(line: UInt64(line)))
        let length = Int(document.lineUtf16Length(line: UInt64(line)))
        let hasNewline = line < Int(document.lineCount()) - 1
        return NSRange(location: start, length: length + (hasNewline ? 1 : 0))
    }

    override func accessibilityString(for range: NSRange) -> String? {
        try? document.textInUtf16Range(start: UInt64(range.location), end: UInt64(NSMaxRange(range)))
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        accessibilityString(for: range).map { NSAttributedString(string: $0) }
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect {
        firstRect(forCharacterRange: range, actualRange: nil)
    }

    // MARK: Inspeção para o harness

    var caretLineForTesting: Int { caretLine }
    var markedTextForTesting: String? { markedText }
}
