// Método de entrada (bloco 3, E6; requisito R5 do ADR 0003).
//
// - O texto marcado (composição do japonês, chinês, coreano, teclas mortas, acentos por
//   pressão prolongada) fica fora do documento até ser confirmado, como na PoC-1: o
//   núcleo só recebe o texto final. Enquanto isso, a view desenha o texto marcado na
//   linha do cursor e responde ao método de entrada num espaço de coordenadas
//   "virtual": o documento com o texto marcado inserido em `anchor`.
// - Toda a composição é uma única unidade de desfazer: um grupo é aberto no começo (se
//   ela começa sobre uma seleção, a remoção da seleção entra no grupo) e fechado ao
//   confirmar ou cancelar. Cancelar sem nada removido não deixa rastro no histórico.
// - Segmentos e sublinhados vêm dos atributos de `setMarkedText`
//   (`NSMarkedClauseSegment`, estilo e cor do sublinhado); o segmento ativo vem com
//   sublinhado grosso.
// - `firstRect` usa a geometria da linha composta (inclusive segmentos de linhas longas)
//   e a rolagem horizontal, para a janela de candidatos ficar junto ao texto marcado.

import AppKit
import CoreText

/// Composição em andamento.
struct Composition {
    /// Texto marcado (ainda fora do documento).
    var text: String
    /// Byte do documento onde o texto marcado está inserido.
    var anchor: Int
    /// Posição UTF-16 do documento em `anchor`.
    var anchorU16: Int
    /// Seleção dentro do texto marcado (UTF-16 do texto marcado).
    var selected: NSRange
    var clauses: [Clause]
    /// Muda a cada `setMarkedText` (invalida a geometria guardada).
    var version: Int
    var length16: Int { text.utf16.count }

    /// Um segmento (cláusula) do texto marcado e o seu sublinhado.
    struct Clause: Equatable {
        /// Intervalo UTF-16 dentro do texto marcado.
        var range: NSRange
        /// Sublinhado grosso (segmento ativo).
        var thick: Bool
        /// Sublinhado duplo.
        var double: Bool
        /// Cor pedida pelo método de entrada (sem ela, a cor do texto).
        var color: CGColor?
        static func == (a: Clause, b: Clause) -> Bool {
            a.range == b.range && a.thick == b.thick && a.double == b.double && a.color.map { c in b.color.map { CFEqual(c, $0) } ?? false } ?? (b.color == nil)
        }
    }

    /// Segmentos a partir dos atributos do texto marcado. Sem atributos, um segmento só,
    /// com sublinhado simples.
    static func clauses(of s: NSAttributedString) -> [Clause] {
        let all = NSRange(location: 0, length: s.length)
        guard all.length > 0 else { return [] }
        var out: [Clause] = []
        var lastSegment: Int?
        s.enumerateAttributes(in: all) { attrs, range, _ in
            let segment = (attrs[.markedClauseSegment] as? NSNumber)?.intValue
            let style = (attrs[.underlineStyle] as? NSNumber)?.intValue ?? NSUnderlineStyle.single.rawValue
            let thick = style & NSUnderlineStyle.thick.rawValue != 0
            let double = style & NSUnderlineStyle.double.rawValue == NSUnderlineStyle.double.rawValue
            let color = (attrs[.underlineColor] as? NSColor)?.cgColor
            let clause = Clause(range: range, thick: thick, double: double, color: color)
            // Trechos seguidos do mesmo segmento, com o mesmo sublinhado, formam um só.
            if let last = out.last, segment == lastSegment, last.thick == clause.thick, last.double == clause.double,
               NSMaxRange(last.range) == range.location {
                out[out.count - 1].range.length += range.length
            } else {
                out.append(clause)
            }
            lastSegment = segment
        }
        return out
    }
}

/// Geometria da linha com o texto marcado: a peça composta (a linha inteira ou o
/// segmento de uma linha longa) e quanto as peças seguintes se deslocam.
struct CompositionGeometry {
    let line: Int
    /// Byte, na linha, onde o texto marcado entra.
    let insertByte: Int
    /// Peça composta com o texto marcado e a sua posição na linha.
    let piece: CTLine
    let pieceX: CGFloat
    /// Início (bytes na linha), tamanho e texto originais da peça substituída.
    let pieceStart: Int
    let pieceBytes: Int
    let pieceText: String
    /// Índice UTF-16, na peça, onde o texto marcado começa.
    let insertU16: Int
    /// Largura a mais das peças seguintes.
    let delta: CGFloat
    let version: Int
}

extension TextViewport {
    // MARK: Estado

    var isComposing: Bool { composition != nil }

    /// Geometria da composição atual (guardada até o texto marcado mudar).
    func compositionGeometry() -> CompositionGeometry? {
        guard let c = composition, let doc = document else { return nil }
        if let g = compositionCache, g.version == c.version { return g }
        let line = doc.line(ofByte: c.anchor)
        guard let vl = doc.visibleLines(first: line, count: 1).first else { return nil }
        let insertByte = c.anchor - vl.startByte
        let g: CompositionGeometry
        if vl.isComplete && vl.utf16Length <= Self.segmentThreshold {
            let (ct, u16) = composeInserting(c.text, into: vl.text, atByte: insertByte)
            let original = lineCache[line] ?? compose(vl.text)
            g = CompositionGeometry(line: line, insertByte: insertByte, piece: ct, pieceX: 0, pieceStart: 0, pieceBytes: vl.byteLength, pieceText: vl.text,
                                    insertU16: u16, delta: Self.width(ct) - Self.width(original), version: c.version)
        } else {
            let s = measuredSegments(line, untilByte: insertByte)
            guard let i = s.entries.lastIndex(where: { $0.start <= insertByte }), let seg = doc.segment(line: line, start: s.entries[i].start) else { return nil }
            let e = s.entries[i]
            let (ct, u16) = composeInserting(c.text, into: seg.text, atByte: insertByte - e.start)
            g = CompositionGeometry(line: line, insertByte: insertByte, piece: ct, pieceX: e.x, pieceStart: e.start, pieceBytes: e.bytes, pieceText: seg.text,
                                    insertU16: u16, delta: Self.width(ct) - e.width, version: c.version)
        }
        compositionCache = g
        return g
    }

    private func composeInserting(_ marked: String, into text: String, atByte b: Int) -> (CTLine, Int) {
        let o = max(0, min(b, text.utf8.count))
        let idx = text.utf8.index(text.utf8.startIndex, offsetBy: o)
        let u16 = text.utf16.distance(from: text.utf16.startIndex, to: idx)
        return (compose(String(text[..<idx]) + marked + String(text[idx...])), u16)
    }

    /// Posição horizontal (coordenadas da linha) do índice UTF-16 `i` do texto marcado.
    func compositionX(_ i: Int) -> CGFloat? {
        guard let g = compositionGeometry() else { return nil }
        return g.pieceX + Self.caretX(g.piece, g.insertU16 + i)
    }

    /// Posição horizontal de um byte do documento na linha da composição, com o texto
    /// marcado no lugar (as posições depois dele se deslocam).
    func composedX(line vl: VisibleLine, offset o: Int) -> CGFloat {
        guard let g = compositionGeometry(), g.line == vl.index, let c = composition else { return xOffset(line: vl, offset: o) }
        if o < g.pieceStart { return xOffset(line: vl, offset: o) }
        if o > g.pieceStart + g.pieceBytes { return xOffset(line: vl, offset: o) + g.delta }
        // Dentro da peça composta: o índice UTF-16 na peça, pulando o texto marcado
        // (o byte da âncora fica antes dele).
        var u = TextViewport.utf16Offset(in: g.pieceText, byteOffset: min(o - g.pieceStart, g.pieceText.utf8.count))
        if o > g.insertByte { u += c.length16 }
        return g.pieceX + Self.caretX(g.piece, u)
    }

    /// Peças da linha da composição: a peça composta no lugar da original e as
    /// seguintes deslocadas.
    func compositionPieces(_ pieces: [LineLayer.Piece], _ g: CompositionGeometry) -> [LineLayer.Piece] {
        let marked = composition?.length16 ?? 0
        if g.pieceX == 0 && pieces.count == 1 && pieces[0].x == 0 {
            return [.init(line: g.piece, x: 0, styles: Self.stylesAroundComposition(pieces[0].styles, at: g.insertU16, length: marked))]
        }
        return pieces.map { p in
            if p.x < g.pieceX { return p }
            if p.x == g.pieceX { return .init(line: g.piece, x: g.pieceX, styles: Self.stylesAroundComposition(p.styles, at: g.insertU16, length: marked)) }
            return .init(line: p.line, x: p.x + g.delta, styles: p.styles)
        }
    }

    /// Estilos da peça com o texto marcado inserido em `at` (R4): o texto antes continua
    /// igual; o depois é deslocado; o texto marcado herda o estilo do trecho em que entra
    /// (dentro dele, ou colado ao fim dele), como a digitação no núcleo. Nenhuma cor some
    /// durante a composição.
    static func stylesAroundComposition(_ styles: StyleRuns, at: Int, length: Int) -> StyleRuns {
        guard length > 0, !styles.isEmpty else { return styles }
        var out: StyleRuns = []
        out.reserveCapacity(styles.count)
        var i = 0
        while i + 2 < styles.count {
            let s = Int(styles[i]), n = Int(styles[i + 1]), st = styles[i + 2]
            let e = s + n
            if e < at {
                out += [UInt32(s), UInt32(n), st]
            } else if s >= at {
                out += [UInt32(s + length), UInt32(n), st]
            } else {
                // Contém o ponto de inserção, ou termina nele: estende sobre o marcado.
                out += [UInt32(s), UInt32(n + length), st]
            }
            i += 3
        }
        return out
    }

    // MARK: Coordenadas virtuais (documento + texto marcado)

    /// UTF-16 virtual → UTF-16 do documento (dentro do texto marcado: a âncora).
    private func documentU16(_ v: Int) -> Int {
        guard let c = composition else { return v }
        if v <= c.anchorU16 { return v }
        return max(c.anchorU16, v - c.length16)
    }

    /// UTF-16 do documento → virtual.
    private func virtualU16(_ u: Int) -> Int {
        guard let c = composition, u > c.anchorU16 else { return u }
        return u + c.length16
    }

    private var virtualLength: Int { (document?.utf16Length ?? 0) + (composition?.length16 ?? 0) }

    // MARK: Ciclo da composição

    /// Abre a composição na posição atual (fecha a digitação agrupada e abre o grupo de
    /// desfazer da composição).
    private func beginComposition(replacing range: NSRange) {
        guard let doc = document else { return }
        endTyping()
        doc.beginUndoGroup()
        if range.location != NSNotFound {
            doc.setSelection(TextSelection(anchor: doc.byte(ofUTF16: range.location), head: doc.byte(ofUTF16: NSMaxRange(range))))
        }
        if !doc.selection.isEmpty {
            // Compor sobre uma seleção a substitui (no mesmo grupo de desfazer).
            didEdit(doc.replaceSelection(with: ""))
        }
    }

    /// Remove do documento a parte de `range` (virtual) fora do texto marcado e devolve
    /// o trecho do documento (bytes) que fica no lugar da composição.
    private func documentRange(replacing range: NSRange) -> Range<Int>? {
        guard let doc = document, let c = composition, range.location != NSNotFound else { return nil }
        let lo = min(range.location, c.anchorU16)
        let hi = max(NSMaxRange(range) - c.length16, c.anchorU16)
        return doc.byte(ofUTF16: lo)..<doc.byte(ofUTF16: max(lo, hi))
    }

    /// Fecha a composição: grava `text` (ou nada) no lugar dela, numa só unidade de
    /// desfazer com o que a composição já tinha removido.
    private func endComposition(inserting text: String?, replacing range: NSRange) {
        guard let doc = document, let c = composition else { return }
        let target = documentRange(replacing: range) ?? (c.anchor..<c.anchor)
        composition = nil
        compositionCache = nil
        if let text, !text.isEmpty || !target.isEmpty {
            doc.setSelection(TextSelection(anchor: target.lowerBound, head: target.upperBound))
            accessibilityEdit(.insert, text)
            didEdit(doc.replaceSelection(with: text))
        } else {
            refreshComposition()
        }
        doc.endUndoGroup()
        onChange?()
    }

    /// Confirma o texto marcado como está (clique, salvar, perder o foco, comandos).
    func commitComposition() {
        guard isComposing else { return }
        unmarkText()
        inputContext?.discardMarkedText()
    }

    /// Descarta o texto marcado sem gravá-lo (desfazer e refazer durante a composição).
    func discardComposition() {
        guard isComposing else { return }
        endComposition(inserting: nil, replacing: NSRange(location: NSNotFound, length: 0))
        inputContext?.discardMarkedText()
    }

    private func refreshComposition() {
        goalX = nil
        restartBlink()
        scrollCaretToVisible()
        needsDisplay = true
    }
}

// MARK: - NSTextInputClient

extension TextViewport: @MainActor NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let doc = document else { return }
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if isComposing {
            // Confirmação: o texto final entra no lugar do texto marcado (ou do intervalo pedido).
            endComposition(inserting: text, replacing: replacementRange)
            return
        }
        guard replacementRange.location != NSNotFound else {
            typeText(text) // teclado: agrupado por pausa e por palavra
            return
        }
        // Substituição pedida pelo sistema (acento por pressão prolongada): unidade própria.
        endTyping()
        doc.setSelection(TextSelection(anchor: doc.byte(ofUTF16: replacementRange.location), head: doc.byte(ofUTF16: NSMaxRange(replacementRange))))
        insert(text)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard let doc = document else { return }
        let attributed = (string as? NSAttributedString) ?? NSAttributedString(string: (string as? String) ?? "")
        let anchor: Int
        if var c = composition {
            if let r = documentRange(replacing: replacementRange), !r.isEmpty {
                // O método de entrada pediu para trocar também texto em volta do marcado:
                // sai do documento (no grupo da composição) e a âncora vai para o início.
                c.anchor = r.lowerBound
                c.anchorU16 = doc.utf16(ofByte: r.lowerBound)
                composition = c
                compositionCache = nil
                doc.setSelection(TextSelection(anchor: r.lowerBound, head: r.upperBound))
                didEdit(doc.replaceSelection(with: ""))
            }
            anchor = c.anchor
        } else {
            guard attributed.length > 0 else { return } // nada a compor
            beginComposition(replacing: replacementRange)
            anchor = doc.selection.head
        }
        guard attributed.length > 0 else {
            // Composição cancelada (texto marcado vazio).
            endComposition(inserting: nil, replacing: NSRange(location: NSNotFound, length: 0))
            return
        }
        let length = attributed.length
        let loc = max(0, min(selectedRange.location == NSNotFound ? length : selectedRange.location, length))
        let len = max(0, min(selectedRange.length, length - loc))
        compositionVersion += 1
        composition = Composition(text: attributed.string, anchor: anchor, anchorU16: doc.utf16(ofByte: anchor),
                                  selected: NSRange(location: loc, length: len), clauses: Composition.clauses(of: attributed), version: compositionVersion)
        compositionCache = nil
        refreshComposition()
    }

    func unmarkText() {
        guard let c = composition else { return }
        endComposition(inserting: c.text, replacing: NSRange(location: NSNotFound, length: 0))
    }

    func hasMarkedText() -> Bool { isComposing }

    func markedRange() -> NSRange {
        guard let c = composition else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: c.anchorU16, length: c.length16)
    }

    func selectedRange() -> NSRange {
        guard let doc = document else { return NSRange(location: 0, length: 0) }
        if let c = composition { return NSRange(location: c.anchorU16 + c.selected.location, length: c.selected.length) }
        let r = doc.selection.range
        let a = doc.utf16(ofByte: r.lowerBound)
        return NSRange(location: a, length: doc.utf16(ofByte: r.upperBound) - a)
    }

    /// Texto do intervalo virtual (documento com o texto marcado).
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let doc = document, range.location != NSNotFound else { return nil }
        let lo = max(0, min(range.location, virtualLength)), hi = max(lo, min(NSMaxRange(range), virtualLength))
        actualRange?.pointee = NSRange(location: lo, length: hi - lo)
        guard let c = composition else { return NSAttributedString(string: doc.text(utf16Range: NSRange(location: lo, length: hi - lo))) }
        var out = ""
        let a = c.anchorU16, b = c.anchorU16 + c.length16
        if lo < a { out += doc.text(utf16Range: NSRange(location: lo, length: min(hi, a) - lo)) }
        if hi > a && lo < b {
            let m = c.text.utf16
            let s = m.index(m.startIndex, offsetBy: max(lo, a) - a), e = m.index(m.startIndex, offsetBy: min(hi, b) - a)
            out += String(c.text.utf16[s..<e]) ?? ""
        }
        if hi > b { out += doc.text(utf16Range: NSRange(location: max(lo, b) - c.length16, length: hi - max(lo, b))) }
        return NSAttributedString(string: out)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.markedClauseSegment, .underlineStyle, .underlineColor]
    }

    /// Retângulo (tela) do começo do intervalo virtual, até o fim da linha: a janela de
    /// candidatos fica junto do texto marcado, também em linhas longas e com rolagem.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let doc = document, let window, range.location != NSNotFound else { return .zero }
        let ox0 = gutterWidth + textInset - frame.minX
        var rect: NSRect
        if let c = composition, range.location >= c.anchorU16, range.location <= c.anchorU16 + c.length16, let g = compositionGeometry() {
            let start = range.location - c.anchorU16
            let end = min(NSMaxRange(range), c.anchorU16 + c.length16) - c.anchorU16
            let x1 = compositionX(start) ?? 0, x2 = compositionX(max(start, end)) ?? x1
            rect = NSRect(x: ox0 + min(x1, x2), y: CGFloat(g.line) * lineHeight - frame.minY, width: abs(x2 - x1), height: lineHeight)
            actualRange?.pointee = NSRange(location: range.location, length: max(start, end) - start)
        } else {
            let p = doc.byte(ofUTF16: documentU16(range.location))
            let line = doc.line(ofByte: p)
            guard let vl = doc.visibleLines(first: line, count: 1).first else { return .zero }
            let lineEnd = vl.startByte + vl.byteLength
            let q = min(lineEnd, max(p, doc.byte(ofUTF16: documentU16(NSMaxRange(range)))))
            let x1 = composedX(line: vl, offset: p - vl.startByte), x2 = composedX(line: vl, offset: q - vl.startByte)
            rect = NSRect(x: ox0 + min(x1, x2), y: CGFloat(line) * lineHeight - frame.minY, width: abs(x2 - x1), height: lineHeight)
            actualRange?.pointee = NSRange(location: range.location, length: virtualU16(doc.utf16(ofByte: q)) - range.location)
        }
        return window.convertToScreen(convert(rect, to: nil))
    }

    /// Índice virtual sob um ponto da tela.
    func characterIndex(for point: NSPoint) -> Int {
        guard let doc = document, let window else { return NSNotFound }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        if let c = composition, let g = compositionGeometry(),
           Int(floor((local.y + frame.minY) / lineHeight)) == g.line {
            let x = local.x - (gutterWidth + textInset) + frame.minX
            let w = Self.width(g.piece)
            if x >= g.pieceX && x <= g.pieceX + w {
                // Dentro da peça composta: índice na peça → virtual.
                let u = CTLineGetStringIndexForPosition(g.piece, CGPoint(x: x - g.pieceX, y: 0))
                let pieceStartU16 = doc.utf16(ofByte: doc.lineStartByte(g.line) + g.pieceStart)
                return pieceStartU16 + max(0, u)
            }
            let adjusted = x > g.pieceX + w ? x - g.delta : x
            let p = position(inLine: g.line, x: adjusted)
            let u = doc.utf16(ofByte: p)
            return u >= c.anchorU16 && p > c.anchor ? u + c.length16 : u
        }
        return virtualU16(doc.utf16(ofByte: position(at: local)))
    }
}
