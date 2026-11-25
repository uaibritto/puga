// E5 (bloco 3): benchmark de digitação na janela real. Cada tecla: edição
// (`insertText`), desenho (`display`) e envio ao servidor de janelas
// (`CATransaction.flush`), com as teclas espaçadas a 60 Hz. Relata p50, p95 e p99.

import AppKit
import QuartzCore

let only = CommandLine.arguments.dropFirst().first
func want(_ n: String) -> Bool { only == nil || n.contains(only!) }

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-e5-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func write(_ name: String, _ bytes: [UInt8]) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data(bytes).write(to: url)
    return url
}

func pct(_ v: [Double]) -> String {
    let s = v.sorted()
    func at(_ p: Double) -> Double { s[min(s.count - 1, max(0, Int((p * Double(s.count)).rounded(.up)) - 1))] * 1000 }
    return String(format: "p50 %6.2f  p95 %6.2f  p99 %6.2f  máx %6.2f ms", at(0.5), at(0.95), at(0.99), s.last! * 1000)
}

final class SearchCount: @unchecked Sendable {
    private var n = 0
    private let lock = NSLock()
    func add() { lock.withLock { n += 1 } }
    func take() -> Int { lock.withLock { defer { n = 0 }; return n } }
}
let benchSearches = SearchCount()
let benchSearchQueue = DispatchQueue(label: "bench-busca")
let benchStore = RecoveryStore(directory: dir.appendingPathComponent("Recovery"))
_ = benchStore.prepare()

struct Sample { var edit = 0.0, draw = 0.0, commit = 0.0; var total: Double { edit + draw + commit }; var lines = 0, segments = 0, measured = 0, drawn = 0 }

@MainActor
func run(_ name: String, url: URL, caret: (EditorDocument) -> Int, keys: Int = 300, text: String = "abcdefghij klmnopqrst ") {
    guard want(name) else { return }
    let wc = DocumentWindowController()
    // D2: com a cópia de recuperação ligada, como no app. ORKA_BENCH_RECOVERY_MAX
    // encurta o intervalo máximo (padrão 30 s) para gravar durante a medição.
    let tracker = RecoveryTracker(store: benchStore)
    if let m = ProcessInfo.processInfo.environment["ORKA_BENCH_RECOVERY_MAX"].flatMap(Double.init) { tracker.maxDelay = m }
    wc.recovery = tracker
    wc.open(url: url)
    // D3: ORKA_BENCH_SEARCH=1 mantém buscas rodando em segundo plano durante a medição
    // (barra aberta, "texto" sem diferenciar maiúsculas, uma busca nova a cada ~1 s,
    // além das refeitas depois de cada edição).
    let searchOn = ProcessInfo.processInfo.environment["ORKA_BENCH_SEARCH"] != nil
    if searchOn {
        wc.search.show(replace: false)
        wc.search.optionsChanged(SearchOptions(text: "texto"))
    }
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    let doc = vp.document!
    vp.window?.makeFirstResponder(vp)
    vp.applySelection(.caret(caret(doc)))
    vp.display(); CATransaction.flush()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    // SINTAXE-INICIO (bloco 6; removido ao compilar o banco contra `main`)
    // Espera o primeiro destaque e mede, à parte, cada resultado aceito: aceitar na
    // thread principal e o quadro que ele provoca.
    var acceptCosts: [Double] = [], resultFrames: [Double] = []
    let waitEnd = Date().addingTimeInterval(30)
    while let s = vp.syntax, !s.isIdle, Date() < waitEnd { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    // ORKA_BENCH_RESULT=1: mede o quadro provocado por cada resultado (desenha e envia
    // entre as teclas, o que muda a cadência; a comparação com `main` é feita sem isso).
    if ProcessInfo.processInfo.environment["ORKA_BENCH_RESULT"] != nil { vp.syntax?.onResult = { _, changed in
        guard changed, let s = vp.syntax else { return }
        let t = CACurrentMediaTime()
        vp.displayIfNeeded(); CATransaction.flush()
        acceptCosts.append(s.lastAcceptCost)
        resultFrames.append(CACurrentMediaTime() - t)
    } }
    let requests0 = vp.syntax?.requests ?? 0, results0 = vp.syntax?.results ?? 0, accepted0 = vp.syntax?.accepted ?? 0
    // SINTAXE-FIM
    var samples: [Sample] = []
    let chars = Array(text)
    var last = CACurrentMediaTime()
    for i in 0..<(keys + 20) {
        let wait = last + 1.0 / 60 - CACurrentMediaTime()
        if wait > 0 { RunLoop.main.run(until: Date().addingTimeInterval(wait)) }
        last = CACurrentMediaTime()
        if searchOn && i % 30 == 0 {
            // Busca completa numa fila própria, sem cancelamento pelas teclas.
            let snap = doc.searchSnapshot()
            benchSearchQueue.async { if snap.findAll(SearchOptions(text: "texto"), limit: 1_000_000) != nil { benchSearches.add() } }
        }
        var s = Sample()
        let t0 = CACurrentMediaTime()
        vp.insertText(String(chars[i % chars.count]), replacementRange: NSRange(location: NSNotFound, length: 0))
        let t1 = CACurrentMediaTime()
        vp.displayIfNeeded()
        let t2 = CACurrentMediaTime()
        CATransaction.flush()
        let t3 = CACurrentMediaTime()
        s.edit = t1 - t0; s.draw = t2 - t1; s.commit = t3 - t2
        s.lines = vp.lastFrame.composedLines; s.segments = vp.lastFrame.composedSegments; s.measured = vp.lastFrame.measuredSegments; s.drawn = vp.lastFrame.drawnLines
        if i >= 20 { samples.append(s) } // aquecimento
    }
    print("\n\(name) (\(samples.count) teclas)")
    print("  tecla → desenho  \(pct(samples.map(\.total)))")
    print("    edição         \(pct(samples.map(\.edit)))")
    print("    desenho        \(pct(samples.map(\.draw)))")
    print("    envio          \(pct(samples.map(\.commit)))")
    print("  evento → desenho pronto (sem envio) \(pct(samples.map { $0.edit + $0.draw }))")
    let full = samples.filter { $0.drawn > 3 }, part = samples.filter { $0.drawn <= 3 }
    if !part.isEmpty {
        print("    quadros parciais (\(part.count))  \(pct(part.map(\.total)))")
        print("      sem envio              \(pct(part.map { $0.edit + $0.draw }))")
    }
    if !full.isEmpty { print("    quadros completos (\(full.count)) \(pct(full.map(\.total)))") }
    let avg = { (k: KeyPath<Sample, Int>) in Double(samples.map { $0[keyPath: k] }.reduce(0, +)) / Double(samples.count) }
    print(String(format: "    por quadro: %.1f linhas desenhadas, %.1f linhas compostas, %.1f segmentos compostos, %.1f segmentos medidos", avg(\.drawn), avg(\.lines), avg(\.segments), avg(\.measured)))
    print("    cópias de recuperação gravadas durante a medição: \(tracker.completedWrites.count)")
    // SINTAXE-INICIO
    if let syn = vp.syntax {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        print("    destaque: modo \(String(describing: doc.highlightMode).replacingOccurrences(of: "Optional(", with: "").replacingOccurrences(of: ")", with: "")), \(syn.requests - requests0) pedidos, \(syn.results - results0) resultados, \(syn.accepted - accepted0) aceitos")
        if !acceptCosts.isEmpty {
            print("    resultado aceito (thread principal)  \(pct(acceptCosts))")
            print("    quadro provocado pelo resultado      \(pct(resultFrames))")
        }
        syn.onResult = nil
    } else {
        print("    destaque: desligado")
    }
    // SINTAXE-FIM
    if searchOn { benchSearchQueue.sync {}; print("    buscas completas concluídas durante a medição: \(benchSearches.take())") }
    tracker.discard()
    benchStore.queue.sync {}
    wc.window?.close()
}

func file(mib: Int) -> [UInt8] {
    let line = Array("    let ação = \"漢字 🎉\"; // comentário com texto\r\n".utf8)
    var b = [UInt8](); b.reserveCapacity(mib << 20)
    while b.count + line.count <= mib << 20 { b += line }
    return b
}
let lineLen = "    let ação = \"漢字 🎉\"; // comentário com texto\r\n".utf8.count

let oneMiB = write("1mib.txt", file(mib: 1))
let hundredMiB = write("100mib.txt", file(mib: 100))
var long = ""
let units = ["abc ", "ação ", "漢字 ", "🎉", "e\u{301}"]
var k = 0
var chars = 0 // `long.count` a cada volta seria quadrático
while chars < 100_000 { let u = units[k % units.count]; long += u; chars += u.count; k += 1 }
precondition(long.count == chars)
let longURL = write("longa.txt", Array(("antes\n" + long + "\ndepois\n").utf8))

run("1 MiB, meio", url: oneMiB, caret: { _ in (1 << 19) / lineLen * lineLen + 20 })
run("100 MiB, meio", url: hundredMiB, caret: { _ in (50 << 20) / lineLen * lineLen + 20 })
do {
    run("linha de 100 mil caracteres, fim", url: longURL, caret: { _ in 6 + long.utf8.count })
    run("linha de 100 mil caracteres, meio", url: longURL, caret: { _ in
        var b = 6 + long.utf8.count / 2
        let s = Array(long.utf8)
        while b - 6 < s.count, (s[b - 6] & 0xC0) == 0x80 { b += 1 }
        return b
    })
}

// Bloco 6: os mesmos cenários em código Rust (destaque ligado; em `main`, sem destaque).
// Código real: as fontes do núcleo, repetidas até o tamanho.
let rustCorpus = try! fm.contentsOfDirectory(atPath: "core/src").filter { $0.hasSuffix(".rs") }.sorted()
    .map { try! String(contentsOfFile: "core/src/\($0)", encoding: .utf8) }.joined()
func rust(bytes n: Int) -> [UInt8] {
    var b = [UInt8](); b.reserveCapacity(n)
    let c = Array(rustCorpus.utf8)
    while b.count + c.count <= n { b += c }
    return b
}
/// Caret no começo de uma linha perto de `fraction` do arquivo, dentro do corpo de uma função.
func rustCaret(_ doc: EditorDocument, _ fraction: Double) -> Int {
    let l = doc.line(ofByte: Int(Double(doc.byteLength) * fraction))
    return doc.lineStartByte(l)
}
let rust1 = write("1mib.rs", rust(bytes: 1 << 20))
let rust4 = write("4mib.rs", rust(bytes: (192 << 20) / 47 - 64 * 1024)) // abaixo do limite do modo completo
let rust100 = write("100mib.rs", rust(bytes: 100 << 20))
let longRust = "fn f() {\n" + String(repeating: "g(\"ação\", 12); ", count: 6_700) + "\n}\n"
let longRustURL = write("longa.rs", Array(longRust.utf8))
run("Rust 1 MiB (modo completo), meio", url: rust1, caret: { rustCaret($0, 0.5) })
run("Rust 4 MiB (modo completo), meio", url: rust4, caret: { rustCaret($0, 0.5) })
run("Rust 100 MiB (modo janela), meio", url: rust100, caret: { rustCaret($0, 0.5) })
run("Rust linha de 100 mil caracteres, meio", url: longRustURL, caret: { d in d.byte(ofUTF16: d.utf16(ofByte: 9 + longRust.utf8.count / 2)) })

// Decomposição do caminho da edição numa linha comum (1 MiB), sem desenho.
if want("decomp") {
    let wc = DocumentWindowController()
    wc.open(url: oneMiB)
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    let doc = vp.document!
    vp.applySelection(.caret((1 << 19) / lineLen * lineLen + 20))
    var parts: [String: [Double]] = [:]
    func time(_ k: String, _ f: () -> Void) { let t = CACurrentMediaTime(); f(); parts[k, default: []].append(CACurrentMediaTime() - t) }
    for _ in 0..<300 {
        time("núcleo replaceSelection") { _ = doc.replaceSelection(with: "x") }
        time("updateSpacerSize") { vp.updateSpacerSize() }
        time("restartBlink") { vp.restartBlink() }
        time("scrollCaretToVisible") { vp.scrollCaretToVisible() }
        time("documentChanged (janela)") { wc.documentChanged() }
        time("lineCount") { _ = doc.lineCount }
        time("visibleLines(60)") { _ = doc.visibleLines(first: 1000, count: 60) }
        time("selection") { _ = doc.selection }
        time("notificações de acessibilidade") { vp.accessibilityEdit(.typing, "a"); vp.postValueChanged() }
        time("insertText completo") { vp.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        var ch: EditChange?
        time("replaceSelection (sem didEdit)") { ch = doc.replaceSelection(with: "z") }
        time("didEdit") { vp.didEdit(ch) }
        vp.displayIfNeeded(); CATransaction.flush()
    }
    print("\nDecomposição (300 repetições)")
    for (k, v) in parts.sorted(by: { $0.key < $1.key }) { print("  \(k.padding(toLength: 26, withPad: " ", startingAt: 0)) \(pct(v))") }
    wc.window?.close()
}

// Decomposição na linha de 100 mil caracteres (cursor no fim).
if want("declonga") {
    let wc = DocumentWindowController()
    wc.open(url: longURL)
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    let doc = vp.document!
    vp.applySelection(.caret(6 + long.utf8.count))
    vp.display(); CATransaction.flush()
    var parts: [String: [Double]] = [:]
    func time(_ k: String, _ f: () -> Void) { let t = CACurrentMediaTime(); f(); parts[k, default: []].append(CACurrentMediaTime() - t) }
    for _ in 0..<100 {
        time("visibleLines(linha, 1)") { _ = doc.visibleLines(first: 1, count: 1) }
        time("visibleLines(0, 60)") { _ = doc.visibleLines(first: 0, count: 60) }
        time("line(ofByte)") { _ = doc.line(ofByte: doc.selection.head) }
        time("lineStartByte") { _ = doc.lineStartByte(1) }
        time("lineCount") { _ = doc.lineCount }
        time("segment(fim)") { _ = doc.segment(line: 1, start: 100) }
        var ch: EditChange?
        time("replaceSelection") { ch = doc.replaceSelection(with: "z") }
        time("didEdit") { vp.didEdit(ch) }
        time("scrollCaretToVisible") { vp.scrollCaretToVisible() }
        time("updateSpacerSize") { vp.updateSpacerSize() }
        time("display") { vp.displayIfNeeded() }
        CATransaction.flush()
    }
    print("\nDecomposição, linha longa (100 repetições)")
    for (k, v) in parts.sorted(by: { $0.key < $1.key }) { print("  \(k.padding(toLength: 26, withPad: " ", startingAt: 0)) \(pct(v))") }
    wc.window?.close()
}
