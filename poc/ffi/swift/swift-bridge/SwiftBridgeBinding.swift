// PoC-2, opção C — adaptador Swift sobre os bindings gerados pelo swift-bridge.

final class SwiftBridgeBinding: EditorCoreBinding {
    static let bindingName = "swift-bridge"

    private let document: BridgeDocument

    init(text: String) {
        document = BridgeDocument(text)
    }

    var revision: UInt64 {
        document.revision()
    }

    func insert(byteOffset: Int, text: String) -> UInt64? {
        document.insert(UInt(clamping: byteOffset), text)
    }

    func delete(start: Int, end: Int) -> UInt64? {
        document.delete(UInt(clamping: start), UInt(clamping: end))
    }

    func consumeViewport(firstLine: Int, lineCount: Int) -> ViewportSummary {
        let viewport = document.viewport(UInt(firstLine), UInt(lineCount))
        let lineStarts = viewport.take_line_starts()
        let spans = viewport.take_packed_spans()
        // `RustVec` e `RustStr` apontam para memória do Rust, sem cópia.
        let spanTriples = UnsafeBufferPointer(start: spans.as_ptr(), count: spans.len())
        return summarizeViewport(
            revision: viewport.viewport_revision(),
            text: viewport.text().toBufferPointer(),
            lineStarts: UnsafeBufferPointer(start: lineStarts.as_ptr(), count: lineStarts.len()),
            spanLengths: stride(from: 1, to: spanTriples.count, by: 3).lazy.map { spanTriples[$0] }
        )
    }

    static func runBackgroundEvents(count: UInt32, handler: @escaping @Sendable (UInt32, UInt64) -> Void) {
        start_background_events(count, SwiftEventListener(handler))
    }
}

/// Tipo exigido pelo bloco `extern "Swift"` do módulo de ponte.
/// Imutável e `Sendable`: o Rust o chama a partir de outra thread.
public final class SwiftEventListener: Sendable {
    let handler: @Sendable (UInt32, UInt64) -> Void
    init(_ handler: @escaping @Sendable (UInt32, UInt64) -> Void) { self.handler = handler }
    public func on_event(sequence: UInt32, sent_nanoseconds: UInt64) { handler(sequence, sent_nanoseconds) }
}
