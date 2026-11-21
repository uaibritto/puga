// PoC-2, opção B — adaptador Swift sobre os bindings gerados pelo UniFFI.

class UniFFIBinding: EditorCoreBinding {
    class var bindingName: String { "UniFFI (registros)" }

    let document: Document

    required init(text: String) {
        document = Document(text: text)
    }

    var revision: UInt64 {
        document.revision()
    }

    func insert(byteOffset: Int, text: String) -> UInt64? {
        // Offsets negativos ou enormes viram erro no núcleo, como no C ABI.
        try? document.insert(byteOffset: UInt64(clamping: byteOffset), text: text)
    }

    func delete(start: Int, end: Int) -> UInt64? {
        try? document.delete(start: UInt64(clamping: start), end: UInt64(clamping: end))
    }

    func consumeViewport(firstLine: Int, lineCount: Int) -> ViewportSummary {
        // Aqui os dados já chegaram copiados para tipos Swift (String, [UInt32], [StyleSpanRecord]).
        var viewport = document.viewport(firstLine: UInt32(firstLine), lineCount: UInt32(lineCount))
        return viewport.text.withUTF8 { text in
            summarizeViewport(
                revision: viewport.revision,
                text: text,
                lineStarts: viewport.lineStarts,
                spanLengths: viewport.spans.lazy.map(\.lengthBytes)
            )
        }
    }

    private final class Listener: EventListener {
        let handler: @Sendable (UInt32, UInt64) -> Void
        init(_ handler: @escaping @Sendable (UInt32, UInt64) -> Void) { self.handler = handler }
        func onEvent(sequence: UInt32, sentNanoseconds: UInt64) { handler(sequence, sentNanoseconds) }
    }

    static func runBackgroundEvents(count: UInt32, handler: @escaping @Sendable (UInt32, UInt64) -> Void) {
        startBackgroundEvents(eventCount: count, listener: Listener(handler))
    }
}

/// Mesma fronteira, mas os inícios de linha e os spans chegam como `Data`
/// empacotado, decodificado aqui sem criar um objeto por span.
final class UniFFIPackedBinding: UniFFIBinding {
    override class var bindingName: String { "UniFFI (bytes empacotados)" }

    override func consumeViewport(firstLine: Int, lineCount: Int) -> ViewportSummary {
        var viewport = document.packedViewport(firstLine: UInt32(firstLine), lineCount: UInt32(lineCount))
        let lineCount = Int(viewport.lineCount)
        let spanCount = Int(viewport.spanCount)
        return viewport.packed.withUnsafeBytes { packed in
            let lineStarts = (0..<lineCount).lazy.map { packed.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
            let spansOffset = lineCount * 4
            let spanLengths = (0..<spanCount).lazy.map {
                packed.loadUnaligned(fromByteOffset: spansOffset + $0 * 9 + 4, as: UInt32.self)
            }
            return viewport.text.withUTF8 { text in
                summarizeViewport(revision: viewport.revision, text: text, lineStarts: lineStarts, spanLengths: spanLengths)
            }
        }
    }
}
