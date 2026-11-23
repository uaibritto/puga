// Superfície de texto somente leitura (bloco 2, RENDERING.md; ADR 0003).
//
// - `TextScrollView` (`NSScrollView`) tem como documento só um espaçador; a
//   `TextViewport` tem o tamanho da área visível e desenha só as linhas visíveis com
//   Core Text. O custo de um quadro depende da janela, não do documento.
// - Rolagem vertical exata (altura de linha fixa) e horizontal (R2): a largura começa
//   estimada e só cresce, conforme as linhas aparecem e são medidas.
// - Linhas longas (R1): segmentos compostos um a um; só os visíveis são desenhados. O
//   prefixo é medido uma vez, dentro de um orçamento por quadro; o que não couber no
//   orçamento continua no próximo ciclo, sem desenhar nada em posição estimada.
// - Sem edição, cursor nem seleção (bloco de edição).

import AppKit
import CoreText
import QuartzCore

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class TextScrollView: NSScrollView {
    let spacer = FlippedView()
    let viewport = TextViewport()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = .textBackgroundColor
        documentView = spacer
        spacer.addSubview(viewport)
        viewport.scrollView = self
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged(_:)), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) não é usado")
    }

    @objc private func clipBoundsChanged(_ note: Notification) {
        viewport.reposition()
    }

    override func tile() {
        super.tile()
        viewport.updateSpacerSize()
        viewport.reposition()
    }

    func show(_ document: EditorDocument?) {
        viewport.setDocument(document)
    }
}

@MainActor
final class TextViewport: NSView {
    weak var scrollView: TextScrollView?
    private(set) var document: EditorDocument?

    // Métricas da fonte.
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let lineHeight: CGFloat
    let ascent: CGFloat
    let advance: CGFloat
    let textInset: CGFloat = 6
    var gutterWidth: CGFloat = 0

    /// Largura conhecida do texto: cresce com as linhas vistas, nunca diminui.
    var knownTextWidth: CGFloat = 0
    /// Linhas onde o último quadro desenhou o cursor ou a seleção (para apagá-los ao
    /// redesenhar só as linhas sujas).
    var drawnSelectionRows: ClosedRange<Int>?

    /// Linhas acima deste tamanho (UTF-16) são segmentadas (R1).
    static let segmentThreshold = 4096
    /// Tempo máximo por quadro para medir prefixos de linhas longas.
    static let measureBudget: TimeInterval = 0.008

    var lineCache: [Int: CTLine] = [:]
    var segmentCache: [SegmentKey: CTLine] = [:]
    var segmented: [Int: SegmentedLine] = [:]

    // Edição (bloco 3, E3; comportamento em TextEditing.swift).
    /// Cursor visível nesta fase do piscar.
    var caretOn = true
    var blinkTimer: Timer?
    /// Posição horizontal de referência para subir e descer linhas.
    var goalX: CGFloat?
    /// Área de transferência (injetável nos testes, para não tocar a do usuário).
    var pasteboard: NSPasteboard = .general
    /// Chamado depois de cada edição (indicador de modificado).
    var onChange: (() -> Void)?

    // Desfazer (bloco 3, E4): agrupamento da digitação e da exclusão.
    enum TypingKind { case inserting, deleting }
    struct Coalescing {
        var kind: TypingKind
        var lastTime: CFTimeInterval
        /// Posição em que a próxima tecla continua o grupo.
        var expectedHead: Int
        var lastWasWord: Bool
    }
    /// Grupo de digitação ou exclusão aberto no núcleo.
    var coalescing: Coalescing?
    /// Relógio das pausas (injetável nos testes).
    var clock: () -> CFTimeInterval = CACurrentMediaTime
    /// Pausa que encerra um grupo de digitação.
    static let typingPause: CFTimeInterval = 1.0

    /// Instrumentação do último quadro (testes e medições).
    struct FrameStats: Equatable {
        var composedLines = 0
        var composedSegments = 0
        var measuredSegments = 0
        /// Linhas desenhadas neste quadro (só as da área suja, E5).
        var drawnLines = 0
        var deferred = false
    }
    private(set) var lastFrame = FrameStats()

    struct SegmentKey: Hashable {
        let line: Int
        let index: Int
    }

    final class SegmentedLine {
        struct Entry {
            let start: Int
            /// Bytes do segmento.
            let bytes: Int
            let x: CGFloat
            let width: CGFloat
            let units: Int
            /// Fim do trecho lido para cortar este segmento (ver `LineSegment.window`).
            let window: Int
        }
        var entries: [Entry] = []
        var nextStart: Int? = 0
        var measuredWidth: CGFloat { entries.last.map { $0.x + $0.width } ?? 0 }
        var measuredUnits: Int { entries.reduce(0) { $0 + $1.units } }

        /// Descarta os segmentos que podem mudar com uma edição no byte `b` da linha:
        /// mantém só os que foram cortados lendo bytes antes de `b`, com pelo menos um byte
        /// intacto depois do trecho lido (o corte continua "truncado"; texto, corte,
        /// largura e posição continuam válidos). Devolve quantos ficaram.
        @discardableResult
        func truncate(atByte b: Int) -> Int {
            var keep = 0
            while keep < entries.count, entries[keep].window < b { keep += 1 }
            if keep < entries.count {
                nextStart = entries[keep].start
                entries.removeSubrange(keep...)
            }
            return keep
        }
    }

    init() {
        let ct = font as CTFont
        ascent = CTFontGetAscent(ct)
        lineHeight = ceil(ascent + CTFontGetDescent(ct) + CTFontGetLeading(ct))
        advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) não é usado")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    // MARK: Documento e geometria

    func setDocument(_ doc: EditorDocument?) {
        document = doc
        lineCache.removeAll()
        segmentCache.removeAll()
        segmented.removeAll()
        knownTextWidth = 0
        let digits = String(max(doc?.lineCount ?? 1, 1)).count
        gutterWidth = CGFloat(max(digits, 2)) * advance + 2 * textInset + 4
        updateSpacerSize()
        scrollView?.contentView.scroll(to: .zero)
        scrollView?.reflectScrolledClipView(scrollView!.contentView)
        reposition()
    }

    func updateSpacerSize() {
        guard let sv = scrollView else { return }
        let visible = sv.contentView.bounds.size
        let lines = CGFloat(document?.lineCount ?? 0)
        let width = max(visible.width, gutterWidth + 2 * textInset + knownTextWidth)
        let height = max(visible.height, lines * lineHeight + textInset)
        if sv.spacer.frame.size != NSSize(width: width, height: height) {
            sv.spacer.setFrameSize(NSSize(width: width, height: height))
        }
    }

    /// Aumenta a largura conhecida para cobrir `w`, em degraus de 32 colunas (E5):
    /// digitar no fim da linha mais larga não muda o tamanho da área rolável a cada
    /// tecla (cada mudança refaz o layout da barra de rolagem). Devolve se cresceu.
    @discardableResult
    func growTextWidth(to w: CGFloat) -> Bool {
        guard w > knownTextWidth else { return false }
        let step = 32 * advance
        knownTextWidth = (w / step).rounded(.up) * step
        return true
    }

    /// Linhas do documento da seleção atual (ou do cursor).
    func selectionRows(_ doc: EditorDocument) -> ClosedRange<Int> {
        let s = doc.selection
        let a = doc.line(ofByte: s.range.lowerBound)
        return a...(s.isEmpty ? a : doc.line(ofByte: s.range.upperBound))
    }

    /// Retângulo (coordenadas desta view) das linhas `rows`, na largura toda.
    func rowsRect(_ rows: ClosedRange<Int>) -> NSRect {
        NSRect(x: 0, y: CGFloat(rows.lowerBound) * lineHeight - frame.minY, width: bounds.width, height: CGFloat(rows.count) * lineHeight)
            .intersection(bounds)
    }

    /// Mantém esta view do tamanho e na posição da área visível.
    func reposition() {
        guard let sv = scrollView else { return }
        let r = sv.contentView.bounds
        if frame != r { frame = r }
        needsDisplay = true
    }

    // MARK: Composição

    private static let tabStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.tabStops = []
        p.defaultTabInterval = 4 * ("0" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]).width
        return p
    }()

    /// `\r` isolado é só desenhado como símbolo (U+240D, também 1 unidade UTF-16);
    /// o texto do documento não muda.
    func compose(_ text: String) -> CTLine {
        let shown = text.contains("\r") ? text.replacingOccurrences(of: "\r", with: "\u{240D}") : text
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: Self.tabStyle,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: shown, attributes: attrs))
    }

    static func width(_ line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// Posição do cursor antes do índice UTF-16 `i` (E5). Em texto só da esquerda para
    /// a direita, é a posição do glifo que começa em `i`, lida direto dos runs: num
    /// segmento de 4 KiB, `CTLineGetOffsetForStringIndex` percorre os clusters e custava
    /// ~3,5 ms por tecla. Sem glifo exato (ligadura, texto da direita para a esquerda),
    /// usa o Core Text.
    static func caretX(_ line: CTLine, _ i: Int) -> CGFloat {
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        guard runs.allSatisfy({ !CTRunGetStatus($0).contains(.rightToLeft) }) else {
            return CTLineGetOffsetForStringIndex(line, i, nil)
        }
        if let last = runs.last {
            let r = CTRunGetStringRange(last)
            if i >= r.location + r.length { return width(line) }
        } else {
            return 0
        }
        for run in runs {
            let r = CTRunGetStringRange(run)
            guard i >= r.location, i < r.location + r.length else { continue }
            let n = CTRunGetGlyphCount(run)
            var indices = [CFIndex](repeating: 0, count: n)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            // Da esquerda para a direita, os índices não diminuem: busca binária.
            var lo = 0, hi = n
            while lo < hi {
                let mid = (lo + hi) / 2
                if indices[mid] < i { lo = mid + 1 } else { hi = mid }
            }
            guard lo < n, indices[lo] == i else { break }
            var p = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: lo, length: 1), &p)
            return p.x
        }
        return CTLineGetOffsetForStringIndex(line, i, nil)
    }

    // MARK: Desenho

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        guard let doc = document, let ctx = NSGraphicsContext.current?.cgContext else { return }
        var stats = FrameStats()
        let scrollX = frame.minX, scrollY = frame.minY
        // Linhas na tela (para os caches) e linhas a desenhar (só as da área suja, E5).
        let visibleFirst = max(0, Int(floor(scrollY / lineHeight)))
        let count = Int(ceil(bounds.height / lineHeight)) + 1
        let visibleRange = visibleFirst..<(visibleFirst + count)
        let first = max(0, Int(floor((scrollY + dirtyRect.minY) / lineHeight)))
        let last = Int(ceil((scrollY + dirtyRect.maxY) / lineHeight))
        let lines = doc.visibleLines(first: first, count: max(0, last - first))
        stats.drawnLines = lines.count

        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.setFillColor(NSColor.textColor.cgColor)
        let originX = gutterWidth + textInset - scrollX
        let viewLeft = scrollX - textInset, viewRight = scrollX + bounds.width - gutterWidth
        let deadline = Date().addingTimeInterval(Self.measureBudget)
        var widest = knownTextWidth

        // Seleção, atrás do texto.
        let sel = doc.selection
        drawnSelectionRows = selectionRows(doc)
        if !sel.isEmpty {
            NSColor.selectedTextBackgroundColor.setFill()
            for vl in lines where sel.range.upperBound >= vl.startByte && sel.range.lowerBound <= vl.startByte + vl.byteLength {
                let a = max(sel.range.lowerBound, vl.startByte) - vl.startByte
                let b = min(sel.range.upperBound, vl.startByte + vl.byteLength) - vl.startByte
                let x1 = xOffset(line: vl, offset: a)
                // Se a seleção passa do fim da linha, inclui o terminador (meio avanço).
                let x2 = sel.range.upperBound > vl.startByte + vl.byteLength ? xOffset(line: vl, offset: vl.byteLength) + advance / 2 : xOffset(line: vl, offset: b)
                NSRect(x: originX + x1, y: CGFloat(vl.index) * lineHeight - scrollY, width: max(0, x2 - x1), height: lineHeight).fill()
            }
            ctx.setFillColor(NSColor.textColor.cgColor)
        }

        for vl in lines {
            let baseline = CGFloat(vl.index) * lineHeight - scrollY + ascent
            if vl.isComplete && vl.utf16Length <= Self.segmentThreshold {
                let line: CTLine
                if let cached = lineCache[vl.index] {
                    line = cached
                } else {
                    line = compose(vl.text)
                    lineCache[vl.index] = line
                    stats.composedLines += 1
                }
                widest = max(widest, Self.width(line))
                ctx.textPosition = CGPoint(x: originX, y: baseline)
                CTLineDraw(line, ctx)
            } else {
                drawSegmented(vl, doc: doc, ctx: ctx, originX: originX, baseline: baseline, viewLeft: viewLeft, viewRight: viewRight, deadline: deadline, widest: &widest, stats: &stats)
            }
        }
        // Cursor, à frente do texto.
        if sel.isEmpty, caretOn, window?.firstResponder === self, let vl = lines.first(where: { sel.head >= $0.startByte && sel.head <= $0.startByte + $0.byteLength }) {
            NSColor.textColor.setFill()
            let x = originX + xOffset(line: vl, offset: sel.head - vl.startByte)
            NSRect(x: floor(x), y: CGFloat(vl.index) * lineHeight - scrollY, width: 1.5, height: lineHeight).fill()
        }
        drawGutter(lines: lines, scrollY: scrollY, dirtyRect: dirtyRect, ctx: ctx)

        // Caches só das linhas visíveis (memória proporcional à janela).
        if lineCache.count > 4 * max(count, 1) { lineCache = lineCache.filter { visibleRange.contains($0.key) } }
        if segmentCache.keys.contains(where: { !visibleRange.contains($0.line) }) {
            segmentCache = segmentCache.filter { visibleRange.contains($0.key.line) }
        }

        lastFrame = stats
        if growTextWidth(to: widest) {
            DispatchQueue.main.async { [weak self] in self?.updateSpacerSize() }
        }
        if stats.deferred {
            DispatchQueue.main.async { [weak self] in self?.needsDisplay = true }
        }
    }

    private func drawSegmented(_ vl: VisibleLine, doc: EditorDocument, ctx: CGContext, originX: CGFloat, baseline: CGFloat, viewLeft: CGFloat, viewRight: CGFloat, deadline: Date, widest: inout CGFloat, stats: inout FrameStats) {
        let s = segmented[vl.index] ?? SegmentedLine()
        segmented[vl.index] = s
        // Mede o prefixo até cobrir a área visível, dentro do orçamento.
        while let next = s.nextStart, s.measuredWidth <= viewRight {
            if Date() > deadline {
                stats.deferred = true
                break
            }
            guard let seg = doc.segment(line: vl.index, start: next) else {
                s.nextStart = nil
                break
            }
            let line = compose(seg.text)
            let w = Self.width(line)
            let x = s.measuredWidth
            s.entries.append(.init(start: seg.start, bytes: seg.text.utf8.count, x: x, width: w, units: seg.text.utf16.count, window: seg.window))
            s.nextStart = seg.next
            stats.measuredSegments += 1
            if x + w >= viewLeft && x <= viewRight {
                segmentCache[SegmentKey(line: vl.index, index: s.entries.count - 1)] = line
                stats.composedSegments += 1
            }
        }
        // Largura: medida + estimativa do resto (cresce até a medida exata).
        let rest = s.nextStart == nil ? 0 : CGFloat(max(0, vl.utf16Length - s.measuredUnits)) * advance
        widest = max(widest, s.measuredWidth + rest)
        // Desenha só os segmentos visíveis, todos em posição medida.
        for (i, e) in s.entries.enumerated() where e.x + e.width >= viewLeft && e.x <= viewRight {
            let key = SegmentKey(line: vl.index, index: i)
            let line: CTLine
            if let cached = segmentCache[key] {
                line = cached
            } else if let seg = doc.segment(line: vl.index, start: e.start) {
                line = compose(seg.text)
                segmentCache[key] = line
                stats.composedSegments += 1
            } else {
                continue
            }
            ctx.textPosition = CGPoint(x: originX + e.x, y: baseline)
            CTLineDraw(line, ctx)
        }
    }

    private func drawGutter(lines: [VisibleLine], scrollY: CGFloat, dirtyRect: NSRect, ctx: CGContext) {
        NSColor.textBackgroundColor.setFill()
        NSRect(x: 0, y: dirtyRect.minY, width: gutterWidth, height: dirtyRect.height).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: gutterWidth - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        ctx.setFillColor(NSColor.secondaryLabelColor.cgColor)
        for vl in lines {
            let number = compose(String(vl.index + 1))
            let w = Self.width(number)
            ctx.textPosition = CGPoint(x: gutterWidth - textInset - 4 - w, y: CGFloat(vl.index) * lineHeight - scrollY + ascent)
            CTLineDraw(number, ctx)
        }
        ctx.setFillColor(NSColor.textColor.cgColor)
    }

    // MARK: Acessibilidade básica (RENDERING.md §6): somente leitura, sob demanda

    private var visibleLineRange: ClosedRange<Int>? {
        guard let doc = document, doc.lineCount > 0 else { return nil }
        let first = max(0, Int(floor(frame.minY / lineHeight)))
        let last = min(doc.lineCount - 1, Int(ceil(frame.maxY / lineHeight)))
        return first <= last ? first...last : nil
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityRoleDescription() -> String? { NSAccessibility.Role.textArea.description(with: nil) }
    override func accessibilityLabel() -> String? { "Texto do documento, somente leitura" }

    override func accessibilityNumberOfCharacters() -> Int { document?.utf16Length ?? 0 }

    override func accessibilityVisibleCharacterRange() -> NSRange {
        guard let doc = document, let lines = visibleLineRange, let start = doc.lineUTF16Start(lines.lowerBound) else { return NSRange(location: 0, length: 0) }
        let end = doc.lineUTF16Start(lines.upperBound + 1) ?? doc.utf16Length
        return NSRange(location: start, length: end - start)
    }

    /// Só o texto visível: o documento inteiro nunca é montado como texto.
    override func accessibilityValue() -> Any? {
        accessibilityString(for: accessibilityVisibleCharacterRange())
    }

    override func accessibilitySelectedTextRange() -> NSRange {
        NSRange(location: accessibilityVisibleCharacterRange().location, length: 0)
    }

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
        accessibilityString(for: range).map { NSAttributedString(string: $0) }
    }

    /// Retângulo na tela da linha que contém o início do intervalo (precisão de linha
    /// no bloco 2; precisão de caractere vem com o cursor, no bloco de edição).
    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let doc = document, let window else { return .zero }
        let line = doc.line(forUTF16: range.location)
        let rect = NSRect(x: gutterWidth, y: CGFloat(line) * lineHeight - frame.minY, width: bounds.width - gutterWidth, height: lineHeight)
        return window.convertToScreen(convert(rect, to: nil))
    }
}
