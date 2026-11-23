// Navegação no texto (bloco 3, E3): movimentos por `Character` (segmentação nativa do
// Swift, que nunca divide clusters: emoji com ZWJ, acentos combinantes, hangul) e por
// palavra, calculados no texto da linha. Os offsets são bytes do documento (sem o BOM).
// O terminador de linha (`\n` ou `\r\n`) é um único passo entre linhas.

import Foundation

/// Uma linha e o seu texto (sem o terminador).
struct LineContext {
    let line: Int
    let start: Int
    let text: String
    var end: Int { start + text.utf8.count }

    /// Offset (bytes, dentro da linha) → índice de `String`, arredondado para um limite
    /// de `Character`.
    func index(at offset: Int) -> String.Index {
        let o = max(0, min(offset, text.utf8.count))
        let raw = text.utf8.index(text.utf8.startIndex, offsetBy: o)
        // Arredonda para o início do Character que contém `raw`.
        var i = text.startIndex
        while i < text.endIndex {
            let next = text.index(after: i)
            if next > raw { return i }
            i = next
        }
        return text.endIndex
    }

    func offset(of index: String.Index) -> Int { text.utf8.distance(from: text.utf8.startIndex, to: index) }
}

extension EditorDocument {
    func lineContext(_ line: Int) -> LineContext {
        LineContext(line: line, start: lineStartByte(line), text: fullLineText(line, cap: .max))
    }

    func lineContext(ofByte b: Int) -> LineContext { lineContext(line(ofByte: b)) }

    /// Posição do `Character` anterior (ou o fim da linha anterior).
    func positionLeft(of p: Int) -> Int {
        let ctx = lineContext(ofByte: p)
        let i = ctx.index(at: p - ctx.start)
        if i > ctx.text.startIndex { return ctx.start + ctx.offset(of: ctx.text.index(before: i)) }
        return ctx.line > 0 ? lineContext(ctx.line - 1).end : ctx.start
    }

    /// Posição do `Character` seguinte (ou o início da linha seguinte).
    func positionRight(of p: Int) -> Int {
        let ctx = lineContext(ofByte: p)
        let i = ctx.index(at: p - ctx.start)
        if i < ctx.text.endIndex { return ctx.start + ctx.offset(of: ctx.text.index(after: i)) }
        return ctx.line + 1 < lineCount ? lineStartByte(ctx.line + 1) : ctx.end
    }

    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    /// Fim da próxima palavra (ou início da linha seguinte, no fim da linha).
    func wordRight(of p: Int) -> Int {
        let ctx = lineContext(ofByte: p)
        var i = ctx.index(at: p - ctx.start)
        if i == ctx.text.endIndex { return positionRight(of: p) }
        while i < ctx.text.endIndex, !Self.isWord(ctx.text[i]) { i = ctx.text.index(after: i) }
        while i < ctx.text.endIndex, Self.isWord(ctx.text[i]) { i = ctx.text.index(after: i) }
        return ctx.start + ctx.offset(of: i)
    }

    /// Início da palavra anterior (ou fim da linha anterior, no início da linha).
    func wordLeft(of p: Int) -> Int {
        let ctx = lineContext(ofByte: p)
        var i = ctx.index(at: p - ctx.start)
        if i == ctx.text.startIndex { return positionLeft(of: p) }
        while i > ctx.text.startIndex, !Self.isWord(ctx.text[ctx.text.index(before: i)]) { i = ctx.text.index(before: i) }
        while i > ctx.text.startIndex, Self.isWord(ctx.text[ctx.text.index(before: i)]) { i = ctx.text.index(before: i) }
        return ctx.start + ctx.offset(of: i)
    }

    /// Palavra (ou o `Character`) que contém a posição: para o clique duplo.
    func wordRange(at p: Int) -> Range<Int> {
        let ctx = lineContext(ofByte: p)
        guard !ctx.text.isEmpty else { return p..<p }
        var i = ctx.index(at: p - ctx.start)
        if i == ctx.text.endIndex { i = ctx.text.index(before: i) }
        guard Self.isWord(ctx.text[i]) else { return (ctx.start + ctx.offset(of: i))..<(ctx.start + ctx.offset(of: ctx.text.index(after: i))) }
        var a = i, b = i
        while a > ctx.text.startIndex, Self.isWord(ctx.text[ctx.text.index(before: a)]) { a = ctx.text.index(before: a) }
        while b < ctx.text.endIndex, Self.isWord(ctx.text[b]) { b = ctx.text.index(after: b) }
        return (ctx.start + ctx.offset(of: a))..<(ctx.start + ctx.offset(of: b))
    }
}
