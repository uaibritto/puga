// Composição por camadas da superfície de texto (bloco 3, R3; decisão do fundador:
// camadas por linha dentro da mesma NSView, compatível com o ADR 0003).
//
// - A `TextViewport` continua sendo a única view do viewport e o Core Text continua
//   desenhando o texto. As camadas são só o mecanismo interno de composição: cada linha
//   visível tem uma camada de texto e uma de número; a margem e o cursor têm as suas.
// - A cada ciclo, a view monta o "plano" de cada linha visível (as `CTLine`, as posições,
//   a seleção, as cores) e só redesenha a camada cujo plano mudou. Rolar e inserir ou
//   remover linhas só movem camadas já rasterizadas.
// - O texto de cada linha é dividido em ladrilhos de largura fixa. Cada ladrilho guarda
//   os glifos que caem nele (fonte, glifo e posição, lidos dos runs do Core Text) e só é
//   redesenhado se eles mudarem: digitar redesenha os ladrilhos do cursor até o fim da
//   linha; a rolagem horizontal só move ladrilhos e desenha os que entram na tela.
// - As camadas ficam em pixels inteiros; a fração da posição vai para dentro do desenho,
//   para o texto cair exatamente onde cairia desenhado direto na view (sem reamostragem).

import AppKit
import CoreText
import QuartzCore

/// Camada sem animações implícitas, que desenha o seu plano.
final class LineLayer: CALayer {
    enum Content: Equatable {
        case tile(TilePlan)
        case selection(SelectionPlan)
        case matches(MatchPlan)
        case underline(UnderlinePlan)
        case number(NumberPlan)
        case gutter(GutterPlan)
    }

    struct Piece: Equatable {
        let line: CTLine
        /// Posição na linha (coordenadas do texto).
        let x: CGFloat
        /// Estilos de sintaxe da peça (UTF-16 relativo ao texto da peça; bloco 6).
        var styles: StyleRuns = []
        static func == (a: Piece, b: Piece) -> Bool { a.line === b.line && a.x == b.x && a.styles == b.styles }
    }

    struct Colors: Equatable {
        let background: CGColor
        let text: CGColor
        let selection: CGColor
        /// Destaque das ocorrências da busca (D3).
        let match: CGColor
        let number: CGColor
        let separator: CGColor
        /// Cor de cada categoria de estilo (índice = categoria; bloco 6).
        let syntax: [CGColor]
    }

    /// Glifos de um run do Core Text (posições em coordenadas da linha).
    struct GlyphRun: Equatable {
        let font: CTFont
        var glyphs: [CGGlyph]
        var positions: [CGPoint]
        /// Categoria de estilo dos glifos (0: cor do texto; bloco 6).
        var style: UInt8 = 0
        static func == (a: GlyphRun, b: GlyphRun) -> Bool { a.style == b.style && a.glyphs == b.glyphs && a.positions == b.positions && CFEqual(a.font, b.font) }
    }

    /// Um ladrilho do texto de uma linha, numa camada transparente com folga acima e
    /// abaixo (a tinta de acentos empilhados e de algumas escritas passa da altura da
    /// linha e aparece sobre as vizinhas, como no desenho direto).
    struct TilePlan: Equatable {
        var runs: [GlyphRun]
        /// Início do ladrilho em coordenadas do texto.
        var start: CGFloat
        /// Fração de pixel entre a camada e o início do ladrilho.
        var shift: CGFloat
        var size: CGSize
        /// Linha de base dentro da camada (ascendente + folga de cima).
        var baseline: CGFloat
        var colors: Colors
        var scale: CGFloat
    }

    /// Sublinhados dos segmentos do texto marcado (E6, R5), em coordenadas desta camada.
    struct UnderlinePlan: Equatable {
        struct Mark: Equatable {
            var x1: CGFloat
            var x2: CGFloat
            var thick: Bool
            var double: Bool
            var color: CGColor
        }
        var marks: [Mark]
        /// Posição (topo) e espessura do sublinhado simples.
        var y: CGFloat
        var thickness: CGFloat
        var size: CGSize
        var scale: CGFloat
    }

    /// Fundo da seleção numa linha (atrás das camadas de texto).
    struct SelectionPlan: Equatable {
        var x: CGFloat
        var width: CGFloat
        var size: CGSize
        var colors: Colors
        var scale: CGFloat
    }

    /// Destaque das ocorrências da busca numa linha (D3), em coordenadas desta camada.
    struct MatchPlan: Equatable {
        var spans: [ClosedRange<CGFloat>]
        var size: CGSize
        var colors: Colors
        var scale: CGFloat
    }

    struct NumberPlan: Equatable {
        var number: CTLine
        var x: CGFloat
        var size: CGSize
        var ascent: CGFloat
        var colors: Colors
        var scale: CGFloat
        static func == (a: NumberPlan, b: NumberPlan) -> Bool {
            a.number === b.number && a.x == b.x && a.size == b.size && a.ascent == b.ascent && a.colors == b.colors && a.scale == b.scale
        }
    }

    struct GutterPlan: Equatable {
        var width: CGFloat
        var size: CGSize
        var colors: Colors
        var scale: CGFloat
    }

    var content: Content?

    override init() {
        super.init()
        contentsGravity = .topLeft
        needsDisplayOnBoundsChange = false
    }

    override init(layer: Any) {
        super.init(layer: layer)
        content = (layer as? LineLayer)?.content
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) não é usado")
    }

    override func action(forKey event: String) -> CAAction? { nil }

    override func draw(in ctx: CGContext) {
        guard let content else { return }
        // Coordenadas de cima para baixo, como na view (que é "flipped").
        if !contentsAreFlipped() {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        switch content {
        case .tile(let p):
            ctx.clear(CGRect(origin: .zero, size: p.size))
            let dx = p.shift - p.start
            ctx.textPosition = .zero
            for run in p.runs {
                let s = Int(run.style)
                ctx.setFillColor(s > 0 && s < p.colors.syntax.count ? p.colors.syntax[s] : p.colors.text)
                // Como o CTLineDraw: posições no espaço do texto, que a matriz de texto
                // invertida leva a (x, linha de base - y) no espaço da camada.
                let pts = run.positions.map { CGPoint(x: dx + $0.x, y: $0.y - p.baseline) }
                CTFontDrawGlyphs(run.font, run.glyphs, pts, run.glyphs.count, ctx)
            }
        case .underline(let p):
            ctx.clear(CGRect(origin: .zero, size: p.size))
            for m in p.marks {
                ctx.setFillColor(m.color)
                let t = m.thick ? 2 * p.thickness : p.thickness
                ctx.fill(CGRect(x: m.x1, y: p.y, width: max(0, m.x2 - m.x1), height: t))
                if m.double { ctx.fill(CGRect(x: m.x1, y: p.y + 2 * t, width: max(0, m.x2 - m.x1), height: t)) }
            }
        case .selection(let p):
            ctx.clear(CGRect(origin: .zero, size: p.size))
            ctx.setFillColor(p.colors.selection)
            ctx.fill(CGRect(x: p.x, y: 0, width: p.width, height: p.size.height))
        case .matches(let p):
            // Opaca, com o fundo: a cor translúcida do destaque é misturada aqui, como
            // no desenho direto (numa camada transparente, a composição mudaria a cor).
            ctx.setFillColor(p.colors.background)
            ctx.fill(CGRect(origin: .zero, size: p.size))
            ctx.setFillColor(p.colors.match)
            for s in p.spans { ctx.fill(CGRect(x: s.lowerBound, y: 0, width: s.upperBound - s.lowerBound, height: p.size.height)) }
        case .number(let p):
            ctx.setFillColor(p.colors.background)
            ctx.fill(CGRect(origin: .zero, size: p.size))
            ctx.setFillColor(p.colors.number)
            ctx.textPosition = CGPoint(x: p.x, y: p.ascent)
            CTLineDraw(p.number, ctx)
        case .gutter(let p):
            ctx.clear(CGRect(origin: .zero, size: p.size))
            ctx.setFillColor(p.colors.background)
            ctx.fill(CGRect(x: 0, y: 0, width: p.width, height: p.size.height))
            ctx.setFillColor(p.colors.separator)
            ctx.fill(CGRect(x: p.width - 1, y: 0, width: 1, height: p.size.height))
        }
    }

    /// Atualiza o plano; só pede um novo desenho se ele mudou. Devolve se pediu.
    @discardableResult
    func update(_ new: Content, frame f: CGRect, scale: CGFloat) -> Bool {
        if frame != f { frame = f }
        if contentsScale != scale { contentsScale = scale }
        if isHidden { isHidden = false }
        guard content != new else { return false }
        content = new
        setNeedsDisplay()
        return true
    }
}

extension TextViewport {
    /// Largura de um ladrilho de texto.
    static let tileWidth: CGFloat = 256

    private func pixelFloor(_ v: CGFloat, _ scale: CGFloat) -> CGFloat { floor(v * scale) / scale }
    private func pixelRound(_ v: CGFloat, _ scale: CGFloat) -> CGFloat { (v * scale).rounded() / scale }

    func installLayers() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        guard let root = layer, textContainer.superlayer == nil else { return }
        for l in [matchContainer, selectionContainer, textContainer, compositionLayer, caretLayer, gutterLayer, numberContainer] { root.addSublayer(l) }
        compositionLayer.isOpaque = false
        compositionLayer.isHidden = true
        gutterLayer.isOpaque = false
    }

    /// Esquece os planos: todas as camadas visíveis são redesenhadas no próximo ciclo.
    func invalidateAllLayers() {
        for l in tileLayers.values { l.content = nil }
        lineTiles.removeAll()
        lineNumbers.removeAll()
        for l in numberLayers.values { l.content = nil }
        for l in selectionLayers.values { l.content = nil }
        for l in matchLayers.values { l.content = nil }
        gutterLayer.content = nil
        needsDisplay = true
    }

    /// Devolve todas as camadas de linha ao estoque (documento novo).
    func resetLayers() {
        for (_, l) in tileLayers { l.isHidden = true; textPool.append(l) }
        for (_, l) in numberLayers { l.isHidden = true; numberPool.append(l) }
        for (_, l) in selectionLayers { l.isHidden = true; selectionPool.append(l) }
        for (_, l) in matchLayers { l.isHidden = true; matchPool.append(l) }
        matchLayers.removeAll()
        tileLayers.removeAll()
        numberLayers.removeAll()
        selectionLayers.removeAll()
        glyphCache.removeAll()
        lineTiles.removeAll()
        lineNumbers.removeAll()
    }

    /// Linhas depois de `line` mudaram de número em `delta` (Enter, apagar quebras):
    /// as camadas acompanham, com o conteúdo já rasterizado. As de `line + 1 ... removed`
    /// (substituídas) voltam ao estoque.
    func shiftLayers(after line: Int, replacedThrough last: Int, by delta: Int) {
        func shift(_ d: [Int: LineLayer], _ pool: inout [LineLayer]) -> [Int: LineLayer] {
            var out: [Int: LineLayer] = [:]
            for (k, l) in d {
                if k <= line { out[k] = l } else if k <= last { l.isHidden = true; pool.append(l) } else { out[k + delta] = l }
            }
            return out
        }
        var tiles: [TileKey: LineLayer] = [:]
        for (k, l) in tileLayers {
            if k.line <= line { tiles[k] = l } else if k.line <= last { l.isHidden = true; textPool.append(l) } else { tiles[TileKey(line: k.line + delta, index: k.index)] = l }
        }
        tileLayers = tiles
        numberLayers = shift(numberLayers, &numberPool)
        lineTiles.removeAll()
        lineNumbers.removeAll()
        selectionLayers = shift(selectionLayers, &selectionPool)
        matchLayers = shift(matchLayers, &matchPool)
    }

    private func dequeueTile(_ key: TileKey) -> LineLayer {
        if let l = tileLayers[key] { return l }
        let l = textPool.popLast() ?? {
            let n = LineLayer()
            n.isOpaque = false
            textContainer.addSublayer(n)
            return n
        }()
        tileLayers[key] = l
        return l
    }

    /// Glifos de uma `CTLine` por ladrilho (em cache enquanto a linha estiver na tela).
    private func glyphs(of line: CTLine) -> LineGlyphs {
        let id = ObjectIdentifier(line)
        if let g = glyphCache[id], g.line === line { return g }
        let g = LineGlyphs(line)
        glyphCache[id] = g
        return g
    }

    private func dequeue(_ index: Int, _ dict: inout [Int: LineLayer], _ pool: inout [LineLayer], into container: CALayer, opaque: Bool) -> LineLayer {
        if let l = dict[index] { return l }
        let l = pool.popLast() ?? {
            let n = LineLayer()
            n.isOpaque = opaque
            container.addSublayer(n)
            return n
        }()
        dict[index] = l
        return l
    }

    private func resolvedColors() -> LineLayer.Colors {
        if let c = cachedColors, c.appearance == effectiveAppearance.name { return c.colors }
        var c: LineLayer.Colors!
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let text = NSColor.textColor.cgColor
            c = LineLayer.Colors(background: NSColor.textBackgroundColor.cgColor, text: text,
                                 selection: NSColor.selectedTextBackgroundColor.cgColor, match: TextViewport.matchColor.cgColor,
                                 number: NSColor.secondaryLabelColor.cgColor,
                                 separator: NSColor.separatorColor.cgColor,
                                 syntax: SyntaxPalette.resolved(text: text))
        }
        cachedColors = (effectiveAppearance.name, c)
        colorsVersion += 1
        return c
    }

    /// Reconcilia as camadas com o estado atual: posições sempre; desenho só onde o
    /// plano da linha mudou.
    func syncLayers() {
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let scale = window?.backingScaleFactor ?? 2
        let colors = resolvedColors()
        root.backgroundColor = colors.background
        for c in [matchContainer, selectionContainer, textContainer, numberContainer] where c.frame != bounds { c.frame = bounds }

        let gutterSize = CGSize(width: ceil(gutterWidth * scale) / scale, height: bounds.height)
        gutterLayer.update(.gutter(.init(width: gutterWidth, size: gutterSize, colors: colors, scale: scale)),
                           frame: CGRect(origin: .zero, size: gutterSize), scale: scale)

        var stats = FrameStats()
        guard let doc = document else {
            resetLayers()
            caretLayer.isHidden = true
            lastFrame = stats
            return
        }
        let scrollX = frame.minX, scrollY = frame.minY
        let first = max(0, Int(floor(scrollY / lineHeight)))
        let count = Int(ceil(bounds.height / lineHeight)) + 1
        let visibleRange = first..<(first + count)
        let lines = visibleLineInfo(doc, visibleRange)

        // Área visível do texto e ladrilhos mantidos (os visíveis e um de cada lado).
        let clipW = max(1, bounds.width - gutterWidth)
        let vL = scrollX - textInset, vR = vL + clipW
        let T = Self.tileWidth, base = -textInset
        let tileFirst = max(0, Int(floor((vL - base) / T)) - 1)
        let tileLast = Int(floor((vR - base) / T)) + 1

        let ox0 = gutterWidth + textInset - scrollX
        let sel = doc.selection
        // Linhas da seleção e do cursor: o início em bytes vem do núcleo (o das linhas em
        // cache pode ter mudado com edições acima delas).
        let selFirst = doc.line(ofByte: sel.range.lowerBound)
        let selLast = sel.isEmpty ? selFirst : doc.line(ofByte: sel.range.upperBound)
        let deadline = Date().addingTimeInterval(Self.measureBudget)
        var widest = knownTextWidth
        // Linha da composição (texto marcado do método de entrada, E6).
        let compGeom = compositionGeometry()
        var used = Set<Int>()
        used.reserveCapacity(lines.count)
        var usedTiles = Set<TileKey>()
        var usedGlyphs = Set<ObjectIdentifier>()
        let numberWidth = max(0, pixelFloor(gutterWidth - 1, scale))
        let inkMargin = ceil(lineHeight / 2)
        var selected = Set<Int>()

        for vl in lines {
            used.insert(vl.index)
            let y = pixelRound(CGFloat(vl.index) * lineHeight - scrollY, scale)

            // Caminho rápido: linha comum sem seleção, com a mesma CTLine, posição, faixa
            // de ladrilhos e cores do último ciclo, e número igual: nada muda na tela.
            if compGeom?.line != vl.index, let known = lineTiles[vl.index], let cached = lineCache[vl.index], known.signature.isSame(cached, styles: lineStyles(vl), y: y, ox0: ox0, first: tileFirst, colors: colorsVersion, scale: scale),
               sel.isEmpty || !(selFirst...selLast).contains(vl.index),
               numberLayers[vl.index] != nil, lineNumbers[vl.index] == NumberSignature(y: y, gutterWidth: gutterWidth, colors: colorsVersion, scale: scale) {
                usedTiles.formUnion(known.keys)
                usedGlyphs.insert(ObjectIdentifier(cached))
                continue
            }

            // Conteúdo: a linha inteira, ou os segmentos medidos da faixa.
            var pieces: [LineLayer.Piece]
            var right: CGFloat
            if vl.isComplete && vl.utf16Length <= Self.segmentThreshold {
                let line: CTLine
                if let cached = lineCache[vl.index] {
                    line = cached
                } else {
                    line = compose(vl.text)
                    lineCache[vl.index] = line
                    stats.composedLines += 1
                }
                right = Self.width(line)
                widest = max(widest, right)
                pieces = [.init(line: line, x: 0, styles: lineStyles(vl))]
            } else {
                (pieces, right) = segmentPieces(vl, doc: doc, from: base + CGFloat(tileFirst) * T, to: base + CGFloat(tileLast + 1) * T, deadline: deadline, widest: &widest, stats: &stats)
            }

            if let g = compGeom, g.line == vl.index {
                pieces = compositionPieces(pieces, g)
                right += g.delta
            }

            // Seleção (se passa do fim da linha, inclui meio avanço).
            var selection: ClosedRange<CGFloat>?
            if !sel.isEmpty && (selFirst...selLast).contains(vl.index) {
                let lineStart = doc.lineStartByte(vl.index)
                let a = max(sel.range.lowerBound, lineStart) - lineStart
                let b = min(sel.range.upperBound, lineStart + vl.byteLength) - lineStart
                let x1 = xOffset(line: vl, offset: a)
                let x2 = sel.range.upperBound > lineStart + vl.byteLength ? xOffset(line: vl, offset: vl.byteLength) + advance / 2 : xOffset(line: vl, offset: b)
                selection = x1...max(x1, x2)
            }
            if let s = selection, s.upperBound > s.lowerBound {
                // Camada da seleção: só o retângulo, em pixels inteiros com a fração dentro.
                let ax = ox0 + s.lowerBound
                let lx = pixelFloor(ax, scale)
                let size = CGSize(width: ceil((ax - lx + s.upperBound - s.lowerBound) * scale) / scale, height: lineHeight)
                let l = dequeue(vl.index, &selectionLayers, &selectionPool, into: selectionContainer, opaque: false)
                l.update(.selection(.init(x: ax - lx, width: s.upperBound - s.lowerBound, size: size, colors: colors, scale: scale)),
                         frame: CGRect(origin: CGPoint(x: lx, y: y), size: size), scale: scale)
                selected.insert(vl.index)
            }

            // Ladrilhos do texto: só os que têm glifos; cada um só é redesenhado se os
            // glifos dele mudaram. Linha igual à do último ciclo (mesmas peças, posição,
            // ladrilhos e cores): nada a fazer.
            let lastWithText = min(tileLast, Int(floor((right + 2 * advance - base) / T)))
            let signature = LineSignature(pieces: pieces, y: y, ox0: ox0, first: tileFirst, last: lastWithText, colors: colorsVersion, scale: scale)
            if let known = lineTiles[vl.index], known.signature == signature {
                usedTiles.formUnion(known.keys)
                for p in pieces { usedGlyphs.insert(ObjectIdentifier(p.line)) }
            } else if tileFirst <= lastWithText {
                var keys: [TileKey] = []
                let tables = pieces.map { p -> (LineGlyphs, CGFloat, StyleRuns) in
                    let g = glyphs(of: p.line)
                    usedGlyphs.insert(ObjectIdentifier(p.line))
                    return (g, p.x, p.styles)
                }
                for k in tileFirst...lastWithText {
                    let start = base + CGFloat(k) * T
                    var runs: [LineLayer.GlyphRun] = []
                    for (g, x, st) in tables { runs += g.runs(tile: k, base: base, width: T, offset: x, overhang: inkMargin, styles: st) }
                    let key = TileKey(line: vl.index, index: k)
                    guard !runs.isEmpty else {
                        if let l = tileLayers[key] { l.isHidden = true; l.content = nil }
                        continue
                    }
                    usedTiles.insert(key)
                    keys.append(key)
                    let ox = ox0 + start
                    let lx = pixelFloor(ox, scale)
                    let shift = ox - lx
                    let size = CGSize(width: T, height: lineHeight + 2 * inkMargin)
                    let plan = LineLayer.TilePlan(runs: runs, start: start, shift: shift, size: size, baseline: inkMargin + ascent, colors: colors, scale: scale)
                    if dequeueTile(key).update(.tile(plan), frame: CGRect(origin: CGPoint(x: lx, y: y - inkMargin), size: size), scale: scale) { stats.drawnLines += 1 }
                }
                lineTiles[vl.index] = (signature, keys)
            } else {
                lineTiles[vl.index] = (signature, [])
            }

            // Número da linha (igual ao do último ciclo: nada a fazer).
            let numberSignature = NumberSignature(y: y, gutterWidth: gutterWidth, colors: colorsVersion, scale: scale)
            if numberLayers[vl.index] != nil, lineNumbers[vl.index] == numberSignature { continue }
            lineNumbers[vl.index] = numberSignature
            let n = dequeue(vl.index, &numberLayers, &numberPool, into: numberContainer, opaque: true)
            let number: CTLine
            if let cached = numberCache[vl.index + 1] {
                number = cached
            } else {
                number = compose(String(vl.index + 1))
                numberCache[vl.index + 1] = number
            }
            let nSize = CGSize(width: numberWidth, height: lineHeight)
            let nPlan = LineLayer.NumberPlan(number: number, x: gutterWidth - textInset - 4 - Self.width(number), size: nSize, ascent: ascent, colors: colors, scale: scale)
            n.update(.number(nPlan), frame: CGRect(origin: CGPoint(x: 0, y: y), size: nSize), scale: scale)
        }

        // Camadas de linhas que saíram da tela voltam ao estoque.
        for (k, l) in tileLayers where !usedTiles.contains(k) { l.isHidden = true; textPool.append(l); tileLayers[k] = nil }
        if lineTiles.keys.contains(where: { !used.contains($0) }) { lineTiles = lineTiles.filter { used.contains($0.key) } }
        if lineNumbers.keys.contains(where: { !used.contains($0) }) { lineNumbers = lineNumbers.filter { used.contains($0.key) } }
        if glyphCache.count > usedGlyphs.count { glyphCache = glyphCache.filter { usedGlyphs.contains($0.key) } }
        for (k, l) in numberLayers where !used.contains(k) { l.isHidden = true; numberPool.append(l); numberLayers[k] = nil }
        for (k, l) in selectionLayers where !selected.contains(k) { l.isHidden = true; selectionPool.append(l); selectionLayers[k] = nil }

        // Ocorrências da busca (D3): camada própria, atrás da seleção e do texto.
        updateMatchLayers(doc, lines, visibleRange, ox0: ox0, scrollY: scrollY, colors: colors, scale: scale)

        // Texto marcado: sublinhados dos segmentos, à frente do texto.
        updateCompositionLayer(compGeom, ox0: ox0, scrollY: scrollY, colors: colors, scale: scale)

        // Cursor, à frente do texto e atrás da margem (na composição, dentro do texto marcado).
        if let c = composition, let g = compGeom, visibleRange.contains(g.line) {
            if caretOn, window?.firstResponder === self, let cx = compositionX(c.selected.location) {
                caretLayer.frame = CGRect(x: floor(ox0 + cx), y: pixelRound(CGFloat(g.line) * lineHeight - scrollY, scale), width: 1.5, height: lineHeight)
                caretLayer.backgroundColor = colors.text
                caretLayer.isHidden = false
            } else {
                caretLayer.isHidden = true
            }
        } else if composition == nil, sel.isEmpty, caretOn, window?.firstResponder === self, let vl = lineInfo[selFirst], visibleRange.contains(selFirst) {
            let x = floor(ox0 + xOffset(line: vl, offset: sel.head - doc.lineStartByte(selFirst)))
            caretLayer.frame = CGRect(x: x, y: pixelRound(CGFloat(vl.index) * lineHeight - scrollY, scale), width: 1.5, height: lineHeight)
            caretLayer.backgroundColor = colors.text
            caretLayer.isHidden = false
        } else {
            caretLayer.isHidden = true
        }

        // Caches só das linhas visíveis (memória proporcional à janela).
        if lineCache.count > 4 * max(count, 1) { lineCache = lineCache.filter { visibleRange.contains($0.key) } }
        if lineInfo.count > 4 * max(count, 1) { lineInfo = lineInfo.filter { visibleRange.contains($0.key) } }
        if numberCache.count > 4 * max(count, 1) { numberCache = numberCache.filter { visibleRange.contains($0.key - 1) } }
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

    /// Destaque das ocorrências da busca nas linhas visíveis (D3). Só vale para a revisão
    /// em que a busca foi feita: depois de uma edição, some até a nova busca terminar
    /// (nunca um destaque no lugar errado).
    private func updateMatchLayers(_ doc: EditorDocument, _ lines: [VisibleLine], _ visibleRange: Range<Int>, ox0: CGFloat, scrollY: CGFloat, colors: LineLayer.Colors, scale: CGFloat) {
        var spans: [Int: [ClosedRange<CGFloat>]] = [:]
        if let h = searchHighlights, h.revision == doc.revision, h.count > 0, let firstLine = lines.first, let lastLine = lines.last {
            let visStart = doc.lineStartByte(firstLine.index)
            let visEnd = lastLine.index + 1 < doc.lineCount ? doc.lineStartByte(lastLine.index + 1) : doc.byteLength + 1
            // Primeira ocorrência que termina depois do início visível (busca binária).
            var lo = 0, hi = h.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if h.range(mid).upperBound <= visStart { lo = mid + 1 } else { hi = mid }
            }
            var byLine: [Int: VisibleLine] = [:]
            for vl in lines { byLine[vl.index] = vl }
            var starts: [Int: Int] = [:]
            func start(_ l: Int) -> Int {
                if let s = starts[l] { return s }
                let s = doc.lineStartByte(l)
                starts[l] = s
                return s
            }
            var i = lo
            while i < h.count, h.range(i).lowerBound < visEnd {
                let r = h.range(i)
                i += 1
                let l1 = max(firstLine.index, doc.line(ofByte: r.lowerBound))
                let l2 = min(lastLine.index, doc.line(ofByte: r.upperBound))
                guard l1 <= l2 else { continue }
                for l in l1...l2 {
                    guard let vl = byLine[l] else { continue }
                    let ls = start(l)
                    let a = max(r.lowerBound, ls) - ls
                    let b = min(r.upperBound, ls + vl.byteLength) - ls
                    let x1 = xOffset(line: vl, offset: a)
                    // Ocorrência que continua na linha de baixo: inclui meio avanço.
                    let x2 = r.upperBound > ls + vl.byteLength ? xOffset(line: vl, offset: vl.byteLength) + advance / 2 : xOffset(line: vl, offset: b)
                    if x2 > x1 { spans[l, default: []].append((ox0 + x1)...(ox0 + x2)) }
                }
            }
        }
        for (l, s) in spans {
            let size = CGSize(width: bounds.width, height: lineHeight)
            let layer = dequeue(l, &matchLayers, &matchPool, into: matchContainer, opaque: true)
            layer.update(.matches(.init(spans: s, size: size, colors: colors, scale: scale)),
                         frame: CGRect(origin: CGPoint(x: 0, y: pixelRound(CGFloat(l) * lineHeight - scrollY, scale)), size: size), scale: scale)
        }
        for (k, l) in matchLayers where spans[k] == nil { l.isHidden = true; matchPool.append(l); matchLayers[k] = nil }
    }

    /// Camada dos sublinhados do texto marcado: a linha inteira, redesenhada só quando os
    /// segmentos, a posição ou as cores mudam.
    private func updateCompositionLayer(_ g: CompositionGeometry?, ox0: CGFloat, scrollY: CGFloat, colors: LineLayer.Colors, scale: CGFloat) {
        guard let g, let c = composition else {
            compositionLayer.isHidden = true
            compositionLayer.content = nil
            return
        }
        let ct = font as CTFont
        let thickness = max(1 / scale, CTFontGetUnderlineThickness(ct))
        // Abaixo da linha de base (no Core Text a posição é negativa para baixo).
        let y = ascent - CTFontGetUnderlinePosition(ct) - thickness / 2
        var marks: [LineLayer.UnderlinePlan.Mark] = []
        for (i, clause) in c.clauses.enumerated() {
            guard let a = compositionX(clause.range.location), let b = compositionX(NSMaxRange(clause.range)) else { continue }
            var x1 = ox0 + min(a, b), x2 = ox0 + max(a, b)
            // Pequeno intervalo entre segmentos vizinhos, como no NSTextView.
            if i > 0 { x1 += 1 }
            if i < c.clauses.count - 1 { x2 -= 1 }
            marks.append(.init(x1: x1, x2: x2, thick: clause.thick, double: clause.double, color: clause.color ?? colors.text))
        }
        let size = CGSize(width: bounds.width, height: lineHeight)
        let plan = LineLayer.UnderlinePlan(marks: marks, y: y, thickness: thickness, size: size, scale: scale)
        compositionLayer.update(.underline(plan), frame: CGRect(origin: CGPoint(x: 0, y: pixelRound(CGFloat(g.line) * lineHeight - scrollY, scale)), size: size), scale: scale)
    }

    /// Linhas visíveis: as que estão em cache e, do núcleo, só as que faltam (em blocos
    /// contíguos). Uma edição tira do cache as linhas alteradas e desloca as de depois.
    private func visibleLineInfo(_ doc: EditorDocument, _ range: Range<Int>) -> [VisibleLine] {
        let end = min(range.upperBound, doc.lineCount)
        guard range.lowerBound < end else { return [] }
        var i = range.lowerBound
        while i < end {
            if lineInfo[i] != nil { i += 1; continue }
            var j = i
            while j < end, lineInfo[j] == nil { j += 1 }
            for vl in doc.visibleLines(first: i, count: j - i) { lineInfo[vl.index] = vl }
            i = j
        }
        return (range.lowerBound..<end).compactMap { lineInfo[$0] }
    }

    /// Segmentos de uma linha longa entre `left` e `right` (coordenadas do texto). Mede o
    /// prefixo até cobrir `right`, dentro do orçamento; nada em posição estimada.
    private func segmentPieces(_ vl: VisibleLine, doc: EditorDocument, from left: CGFloat, to right: CGFloat, deadline: Date, widest: inout CGFloat, stats: inout FrameStats) -> ([LineLayer.Piece], CGFloat) {
        let s = segmented[vl.index] ?? SegmentedLine()
        segmented[vl.index] = s
        while let next = s.nextStart, s.measuredWidth <= right {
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
            if x + w >= left && x <= right {
                segmentCache[SegmentKey(line: vl.index, index: s.entries.count - 1)] = line
                stats.composedSegments += 1
            }
        }
        // Largura: medida + estimativa do resto (cresce até a medida exata).
        let rest = s.nextStart == nil ? 0 : CGFloat(max(0, vl.utf16Length - s.measuredUnits)) * advance
        widest = max(widest, s.measuredWidth + rest)
        var pieces: [LineLayer.Piece] = []
        for (i, e) in s.entries.enumerated() where e.x + e.width >= left && e.x <= right {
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
            pieces.append(.init(line: line, x: e.x, styles: syntax == nil ? [] : styles(forSegment: vl.index, start: e.start, bytes: e.bytes)))
        }
        return (pieces, s.measuredWidth)
    }
}

/// Ladrilho `index` do texto da linha `line`.
struct TileKey: Hashable {
    let line: Int
    let index: Int
}

/// Glifos de uma `CTLine`, com o recorte por ladrilho guardado. Os glifos de cada run
/// só são lidos quando o run cai num ladrilho pedido (uma linha com várias escritas
/// tem milhares de runs, e só os da área visível interessam).
final class LineGlyphs {
    struct Run {
        let font: CTFont
        let glyphs: [CGGlyph]
        let positions: [CGPoint]
        let advances: [CGSize]
        /// Índice UTF-16 (no texto da linha) de cada glifo: a cor vem do estilo dele.
        let indices: [CFIndex]
    }
    let line: CTLine
    private let ctRuns: [CTRun]
    /// Extensão horizontal de cada run (início, fim), lida sob demanda.
    private var extents: [ClosedRange<CGFloat>?]
    private var data: [Int: Run] = [:]
    private struct Key: Hashable { let tile: Int; let base: CGFloat; let width: CGFloat; let offset: CGFloat }
    private var tiles: [Key: [TileRun]] = [:]

    init(_ line: CTLine) {
        self.line = line
        ctRuns = CTLineGetGlyphRuns(line) as! [CTRun]
        extents = Array(repeating: nil, count: ctRuns.count)
    }

    private func extent(_ i: Int) -> ClosedRange<CGFloat> {
        if let e = extents[i] { return e }
        let run = ctRuns[i]
        var p = CGPoint.zero
        if CTRunGetGlyphCount(run) > 0 { CTRunGetPositions(run, CFRange(location: 0, length: 1), &p) }
        let w = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
        // Da direita para a esquerda, a primeira posição pode estar no fim: cobre os dois lados.
        let e = (p.x - w)...(p.x + w)
        extents[i] = e
        return e
    }

    private func run(_ i: Int) -> Run {
        if let r = data[i] { return r }
        let run = ctRuns[i]
        let n = CTRunGetGlyphCount(run)
        var g = [CGGlyph](repeating: 0, count: n), p = [CGPoint](repeating: .zero, count: n), a = [CGSize](repeating: .zero, count: n)
        var ix = [CFIndex](repeating: 0, count: n)
        CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &g)
        CTRunGetPositions(run, CFRange(location: 0, length: 0), &p)
        CTRunGetAdvances(run, CFRange(location: 0, length: 0), &a)
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &ix)
        let attrs = CTRunGetAttributes(run) as NSDictionary
        let r = Run(font: attrs[kCTFontAttributeName as String] as! CTFont, glyphs: g, positions: p, advances: a, indices: ix)
        data[i] = r
        return r
    }

    /// Glifos de um run que caem num ladrilho, com o índice UTF-16 de cada um.
    private struct TileRun {
        let font: CTFont
        var glyphs: [CGGlyph]
        var positions: [CGPoint]
        var indices: [CFIndex]
    }

    /// Glifos cuja tinta pode cair no ladrilho `k` (de largura `width`, a partir de
    /// `base`, em coordenadas do texto), com as posições deslocadas por `offset`
    /// (posição desta linha no texto), divididos pela categoria de estilo de cada glifo
    /// (`styles`: trincas UTF-16 `[início, tamanho, estilo]` relativas ao texto da linha).
    /// A cor não muda a composição: as posições são as mesmas com ou sem estilos.
    func runs(tile k: Int, base: CGFloat, width: CGFloat, offset: CGFloat, overhang: CGFloat, styles: StyleRuns = []) -> [LineLayer.GlyphRun] {
        let pieces = tileRuns(tile: k, base: base, width: width, offset: offset, overhang: overhang)
        guard !styles.isEmpty else { return pieces.map { .init(font: $0.font, glyphs: $0.glyphs, positions: $0.positions) } }
        func style(at i: CFIndex) -> UInt8 {
            // Busca binária nas trincas (ordenadas, sem sobreposição).
            var lo = 0, hi = styles.count / 3
            while lo < hi {
                let mid = (lo + hi) / 2
                let s = Int(styles[3 * mid]), e = s + Int(styles[3 * mid + 1])
                if i < s { hi = mid } else if i >= e { lo = mid + 1 } else { return UInt8(truncatingIfNeeded: styles[3 * mid + 2]) }
            }
            return 0
        }
        var out: [LineLayer.GlyphRun] = []
        for r in pieces {
            var cur: LineLayer.GlyphRun?
            for j in r.glyphs.indices {
                let st = style(at: r.indices[j])
                if cur?.style != st {
                    if let c = cur { out.append(c) }
                    cur = .init(font: r.font, glyphs: [], positions: [], style: st)
                }
                cur!.glyphs.append(r.glyphs[j])
                cur!.positions.append(r.positions[j])
            }
            if let c = cur { out.append(c) }
        }
        return out
    }

    private func tileRuns(tile k: Int, base: CGFloat, width: CGFloat, offset: CGFloat, overhang: CGFloat) -> [TileRun] {
        let key = Key(tile: k, base: base, width: width, offset: offset)
        if let cached = tiles[key] { return cached }
        let a = base + CGFloat(k) * width - offset, b = a + width
        var out: [TileRun] = []
        for i in ctRuns.indices {
            let e = extent(i)
            guard e.lowerBound - overhang < b && e.upperBound + overhang > a else { continue }
            let r = run(i)
            var gs: [CGGlyph] = [], ps: [CGPoint] = [], ix: [CFIndex] = []
            for j in r.glyphs.indices {
                let x = r.positions[j].x
                if x - overhang < b && x + r.advances[j].width + overhang > a {
                    gs.append(r.glyphs[j])
                    ps.append(CGPoint(x: x + offset, y: r.positions[j].y))
                    ix.append(r.indices[j])
                }
            }
            if !gs.isEmpty { out.append(.init(font: r.font, glyphs: gs, positions: ps, indices: ix)) }
        }
        tiles[key] = out
        return out
    }
}

/// O que define os ladrilhos de uma linha num ciclo (igual ⇒ nada muda na tela).
struct LineSignature: Equatable {
    let pieces: [LineLayer.Piece]
    let y: CGFloat
    let ox0: CGFloat
    let first: Int
    let last: Int
    /// Versão das cores resolvidas (muda com a aparência).
    let colors: Int
    let scale: CGFloat

    /// Mesma linha comum (uma só peça, a `line`) na mesma posição e faixa.
    func isSame(_ line: CTLine, styles: StyleRuns, y: CGFloat, ox0: CGFloat, first: Int, colors: Int, scale: CGFloat) -> Bool {
        pieces.count == 1 && pieces[0].line === line && pieces[0].x == 0 && pieces[0].styles == styles && self.y == y && self.ox0 == ox0 && self.first == first && self.colors == colors && self.scale == scale
    }
}

/// O que define a camada do número de uma linha.
struct NumberSignature: Equatable {
    let y: CGFloat
    let gutterWidth: CGFloat
    let colors: Int
    let scale: CGFloat
}
