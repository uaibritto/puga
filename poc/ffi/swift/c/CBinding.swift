// PoC-2, opção A — adaptador Swift sobre o C ABI escrito à mão.

import OrkaFFI

final class CBinding: EditorCoreBinding {
    static let bindingName = "C ABI manual"

    private let document: OpaquePointer

    init(text: String) {
        var text = text
        document = text.withUTF8 { orka_document_create($0.baseAddress, $0.count) }!
    }

    deinit {
        orka_document_destroy(document)
    }

    var revision: UInt64 {
        orka_document_revision(document)
    }

    func insert(byteOffset: Int, text: String) -> UInt64? {
        var text = text
        var revision: UInt64 = 0
        let status = text.withUTF8 { orka_document_insert(document, byteOffset, $0.baseAddress, $0.count, &revision) }
        return status == OrkaStatusOk ? revision : nil
    }

    func delete(start: Int, end: Int) -> UInt64? {
        var revision: UInt64 = 0
        return orka_document_delete(document, start, end, &revision) == OrkaStatusOk ? revision : nil
    }

    func consumeViewport(firstLine: Int, lineCount: Int) -> ViewportSummary {
        let viewport = orka_document_viewport(document, firstLine, lineCount)!
        defer { orka_viewport_destroy(viewport) }
        // Sem cópia: o Swift lê diretamente a memória do Rust, que vive até o `defer`.
        let view = orka_viewport_view(viewport)
        return summarizeViewport(
            revision: view.revision,
            text: UnsafeBufferPointer(start: view.text, count: view.text_length),
            lineStarts: UnsafeBufferPointer(start: view.line_starts, count: view.line_count),
            spanLengths: UnsafeBufferPointer(start: view.spans, count: view.span_count).lazy.map(\.length_bytes)
        )
    }

    /// Caixa imutável: pode ser chamada de qualquer thread.
    private final class EventHandlerBox: Sendable {
        let handler: @Sendable (UInt32, UInt64) -> Void
        init(_ handler: @escaping @Sendable (UInt32, UInt64) -> Void) { self.handler = handler }
    }

    static func runBackgroundEvents(count: UInt32, handler: @escaping @Sendable (UInt32, UInt64) -> Void) {
        // O Rust guarda a referência até chamar `release`.
        let context = Unmanaged.passRetained(EventHandlerBox(handler)).toOpaque()
        orka_spawn_background_events(
            count,
            { context, sequence, sent in
                Unmanaged<EventHandlerBox>.fromOpaque(context!).takeUnretainedValue().handler(sequence, sent)
            },
            { context in Unmanaged<EventHandlerBox>.fromOpaque(context!).release() },
            context
        )
    }
}
