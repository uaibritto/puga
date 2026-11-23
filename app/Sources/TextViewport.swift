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
// - Desenho por camadas internas, uma por linha (R3, TextLayers.swift).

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

    // Camadas internas de composição (R3; TextLayers.swift).
    let selectionContainer: CALayer = LineLayer()
    let textContainer: CALayer = LineLayer()
    let numberContainer: CALayer = LineLayer()
    let gutterLayer = LineLayer()
    let caretLayer: CALayer = LineLayer()
    var tileLayers: [TileKey: LineLayer] = [:]
    var glyphCache: [ObjectIdentifier: LineGlyphs] = [:]
    /// Assinatura e ladrilhos de cada linha no último ciclo (linha igual ⇒ pulada).
    var lineTiles: [Int: (signature: LineSignature, keys: [TileKey])] = [:]
    var lineNumbers: [Int: NumberSignature] = [:]
    var numberLayers: [Int: LineLayer] = [:]
    var textPool: [LineLayer] = []
    var numberPool: [LineLayer] = []
    var selectionLayers: [Int: LineLayer] = [:]
    var selectionPool: [LineLayer] = []
    var numberCache: [Int: CTLine] = [:]
    /// Algo mudou desde a última reconciliação (o AppKit chama `updateLayer` de novo no
    /// envio do quadro; sem mudança, não há o que refazer).
    var layersDirty = true

    /// Linhas acima deste tamanho (UTF-16) são segmentadas (R1).
    static let segmentThreshold = 4096
    /// Tempo máximo por quadro para medir prefixos de linhas longas.
    static let measureBudget: TimeInterval = 0.008

    var lineCache: [Int: CTLine] = [:]
    /// Texto e medidas das linhas visíveis (o início em bytes não é usado daqui: muda com
    /// edições acima da linha).
    var lineInfo: [Int: VisibleLine] = [:]
    var cachedColors: (appearance: NSAppearance.Name, colors: LineLayer.Colors)?

    // Método de entrada (E6, TextComposition.swift).
    var composition: Composition?
    var compositionCache: CompositionGeometry?
    var compositionVersion = 0
    let compositionLayer = LineLayer()
    var colorsVersion = 0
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
        /// Camadas de linha redesenhadas neste quadro (as demais só se movem ou ficam).
        var drawnLines = 0
        var deferred = false
    }
    var lastFrame = FrameStats()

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
        installLayers()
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
        lineInfo.removeAll()
        segmentCache.removeAll()
        segmented.removeAll()
        numberCache.removeAll()
        composition = nil
        compositionCache = nil
        resetLayers()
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

    // MARK: Desenho (por camadas, TextLayers.swift)

    override var wantsUpdateLayer: Bool { true }

    override var needsDisplay: Bool {
        didSet { if needsDisplay { layersDirty = true } }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        layersDirty = true
        super.setNeedsDisplay(invalidRect)
    }

    override func updateLayer() {
        guard layersDirty else { return }
        layersDirty = false
        syncLayers()
    }

    // Escala ou espaço de cores da janela mudaram (outra tela, janela entrando na
    // tela): tudo o que foi rasterizado antes é refeito.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidateAllLayers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        invalidateAllLayers()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cachedColors = nil
        needsDisplay = true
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
