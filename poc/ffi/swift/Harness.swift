// PoC-2 — Harness de benchmark comum às três fronteiras.
//
// Compilado em modo Swift 6 (concorrência estrita) com alvo macOS 15, para que
// qualquer incompatibilidade do código gerado por cada ferramenta apareça na
// compilação, não em produção.

import Foundation
import Dispatch
import Synchronization

/// O que a camada de apresentação precisa da fronteira, nesta PoC.
protocol EditorCoreBinding: AnyObject {
    static var bindingName: String { get }
    init(text: String)
    var revision: UInt64 { get }
    /// Devolve a nova revisão, ou `nil` se o núcleo rejeitar a edição.
    func insert(byteOffset: Int, text: String) -> UInt64?
    func delete(start: Int, end: Int) -> UInt64?
    /// Lê o viewport e o "consome" como a renderização faria: uma `String` por
    /// linha e uma passada pelos spans de estilo.
    func consumeViewport(firstLine: Int, lineCount: Int) -> ViewportSummary
    /// Recebe `count` eventos enviados de uma thread do Rust.
    static func runBackgroundEvents(count: UInt32, handler: @escaping @Sendable (UInt32, UInt64) -> Void)
}

struct ViewportSummary: Equatable {
    var revision: UInt64 = 0
    var lineCount = 0
    var utf16Length = 0
    var spanCount = 0
    var styledBytes = 0
}

/// Consumo comum: a mesma quantidade de trabalho do lado Swift, qualquer que
/// seja a fronteira. Só muda de onde vêm os bytes.
func summarizeViewport(
    revision: UInt64,
    text: UnsafeBufferPointer<UInt8>,
    lineStarts: some RandomAccessCollection<UInt32>,
    spanLengths: some Sequence<UInt32>
) -> ViewportSummary {
    var summary = ViewportSummary(revision: revision, lineCount: lineStarts.count)
    var lineIterator = lineStarts.makeIterator()
    guard var lineStart = lineIterator.next().map(Int.init) else { return summary }
    while true {
        let next = lineIterator.next().map(Int.init)
        let lineEnd = next ?? text.count
        let line = String(decoding: UnsafeBufferPointer(rebasing: text[lineStart..<lineEnd]), as: UTF8.self)
        summary.utf16Length += line.utf16.count
        guard let next else { break }
        lineStart = next
    }
    for length in spanLengths {
        summary.spanCount += 1
        summary.styledBytes += Int(length)
    }
    return summary
}

// MARK: - Medição

/// Mesmo relógio usado pelo Rust (`CLOCK_UPTIME_RAW`), para medir a latência
/// de eventos entre threads dos dois lados.
@inline(__always)
func monotonicNanoseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
}

func formatNanoseconds(_ value: Double) -> String {
    if value < 1_000 { return "\(Int(value.rounded())) ns" }
    if value < 1_000_000 { return String(format: "%.1f µs", value / 1_000) }
    return String(format: "%.2f ms", value / 1_000_000)
}

func reportSamples(_ binding: String, _ scenario: String, _ samples: [UInt64]) {
    let sorted = samples.sorted()
    func percentile(_ fraction: Double) -> Double {
        Double(sorted[Int((Double(sorted.count - 1) * fraction).rounded())])
    }
    print("| \(binding) | \(scenario) | \(formatNanoseconds(percentile(0.5))) | \(formatNanoseconds(percentile(0.99))) | \(formatNanoseconds(Double(sorted.last!))) | \(sorted.count) |")
}

func measureEach(_ count: Int, _ operation: (Int) -> Void) -> [UInt64] {
    var samples: [UInt64] = []
    samples.reserveCapacity(count)
    for index in 0..<count {
        let start = monotonicNanoseconds()
        operation(index)
        samples.append(monotonicNanoseconds() - start)
    }
    return samples
}

/// Texto idêntico ao `generate_source_text` do núcleo Rust.
func generateSourceText(minimumBytes: Int) -> String {
    let lines = [
        "fn calculate_document_line_count(document: &Document) -> usize {",
        "    let current_document_revision = document.revision();",
        "    for (line_index, line) in document.lines().enumerate() {",
        "        if line.is_empty() { return 0; }",
        "    // Comentário com acentuação: edição, revisão, coração.",
        "    let message = \"Olá, mundo! 你好 🚀👩‍💻\";",
        "    let limit = 4096 + 128 * index;",
        "}",
    ]
    var text = ""
    text.reserveCapacity(minimumBytes + 128)
    var index = 0
    while text.utf8.count < minimumBytes {
        text += lines[index % lines.count]
        text += "\n"
        index += 7
    }
    return text
}

// MARK: - Cenários

func runAllBenchmarks<Binding: EditorCoreBinding>(_ binding: Binding.Type) {
    let name = Binding.bindingName
    let text = generateSourceText(minimumBytes: 10 * 1024 * 1024)
    let lineCount = text.utf8.reduce(1) { $0 + ($1 == UInt8(ascii: "\n") ? 1 : 0) }

    // Criar o documento: 10 MiB atravessam a fronteira uma vez.
    var document: Binding! = nil
    reportSamples(name, "criar documento de 10 MiB", measureEach(5) { _ in document = Binding(text: text) })

    // Correção: o núcleo rejeita edições inválidas sem derrubar o processo.
    precondition(document.insert(byteOffset: Int.max / 2, text: "x") == nil, "offset inválido aceito")
    let accentOffset = text.utf8.firstIndex(of: 0xC3).map { text.utf8.distance(from: text.utf8.startIndex, to: $0) }!
    precondition(document.insert(byteOffset: accentOffset + 1, text: "x") == nil, "meio de caractere aceito")
    precondition(document.delete(start: 10, end: 5) == nil, "intervalo invertido aceito")

    // Custo fixo de uma chamada: média de 1 milhão de chamadas triviais,
    // porque uma chamada isolada fica abaixo da resolução do relógio (~42 ns).
    do {
        let iterations = 1_000_000
        var checksum: UInt64 = 0
        let start = monotonicNanoseconds()
        for _ in 0..<iterations { checksum &+= document.revision }
        let average = Double(monotonicNanoseconds() - start) / Double(iterations)
        precondition(checksum != 1)  // impede que o compilador elimine o laço
        print("| \(name) | chamada trivial (média) | \(formatNanoseconds(average)) | | | \(iterations) |")
    }

    let middleOffset = text.utf8.count / 2 - (text.utf8.count / 2) % 64
    var cursor = (text.utf8[..<text.utf8.index(text.utf8.startIndex, offsetBy: middleOffset)].lastIndex(of: UInt8(ascii: "\n"))).map {
        text.utf8.distance(from: text.utf8.startIndex, to: $0) + 1
    }!

    reportSamples(name, "inserir 1 caractere", measureEach(2_000) { _ in
        cursor = cursor + 1
        _ = document.insert(byteOffset: cursor - 1, text: "a")!
    })

    // Ciclo completo de uma tecla: editar + ler o viewport visível + consumir.
    let middleLine = lineCount / 2
    reportSamples(name, "tecla: inserir + viewport 60 linhas", measureEach(2_000) { _ in
        cursor += 1
        let revision = document.insert(byteOffset: cursor - 1, text: "b")!
        let summary = document.consumeViewport(firstLine: middleLine - 30, lineCount: 60)
        precondition(summary.revision == revision && summary.lineCount == 60)
    })

    // Monitor 4K com fonte pequena: cerca de 150 linhas visíveis.
    reportSamples(name, "viewport 150 linhas", measureEach(2_000) { index in
        let summary = document.consumeViewport(firstLine: (index * 37) % (lineCount - 150), lineCount: 150)
        precondition(summary.lineCount == 150 && summary.spanCount > 0)
    })

    reportSamples(name, "rolagem: viewport 150 linhas, +3 linhas", measureEach(2_000) { index in
        _ = document.consumeViewport(firstLine: 1_000 + index * 3, lineCount: 150)
    })

    reportSamples(name, "apagar 1 caractere", measureEach(1_000) { _ in
        cursor -= 1
        _ = document.delete(start: cursor, end: cursor + 1)!
    })

    // Eventos de uma thread do Rust até uma closure Swift.
    let eventCount: UInt32 = 500
    let latencies = Mutex<[UInt64]>([])
    let finished = DispatchSemaphore(value: 0)
    Binding.runBackgroundEvents(count: eventCount) { sequence, sentNanoseconds in
        let received = monotonicNanoseconds()
        let count = latencies.withLock { values in
            values.append(received - sentNanoseconds)
            return values.count
        }
        if count == Int(eventCount) { finished.signal() }
    }
    finished.wait()
    reportSamples(name, "evento Rust → Swift (outra thread)", latencies.withLock { $0 })

    document = nil
}

func printTableHeader() {
    print("| Fronteira | Cenário | p50 | p99 | máx | amostras |")
    print("| --- | --- | --- | --- | --- | --- |")
}
