// E4 (bloco 2): testes e medições da superfície de texto (TextScrollView real).

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

func ms(_ t: TimeInterval) -> String { String(format: "%.2f ms", t * 1000) }

func percentiles(_ v: [TimeInterval]) -> String {
    let s = v.sorted()
    func at(_ p: Double) -> TimeInterval { s[min(s.count - 1, max(0, Int((p * Double(s.count)).rounded(.up)) - 1))] }
    return "p50 \(ms(at(0.5))), p95 \(ms(at(0.95))), máx \(ms(s.last!)) (n=\(s.count))"
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-e4-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }

func write(_ name: String, _ bytes: [UInt8]) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data(bytes).write(to: url)
    return url
}

// Janela real, para o Core Text desenhar.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
let sv = TextScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
window.contentView = sv
window.orderFrontRegardless()

/// Processa o que ficou na fila principal (crescimento da largura, redesenhos adiados).
@MainActor
func pump() {
    for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
}

/// Tempos do último quadro: desenho (custo do Orka) e desenho + envio ao servidor de
/// janelas (`CATransaction.flush`).
nonisolated(unsafe) var lastDraw: TimeInterval = 0

/// Rola até `p` e desenha um quadro; devolve desenho + envio. Com `paced`, espera até
/// completar 16,7 ms desde o quadro anterior (rolagem a 60 Hz), para o envio não
/// medir a fila de quadros acumulados no servidor de janelas.
nonisolated(unsafe) var lastFrameStart: CFTimeInterval = 0
@MainActor
@discardableResult
func frame(_ p: NSPoint, paced: Bool = false) -> TimeInterval {
    if paced {
        let wait = lastFrameStart + 1.0 / 60 - CACurrentMediaTime()
        if wait > 0 { RunLoop.main.run(until: Date().addingTimeInterval(wait)) }
    }
    lastFrameStart = CACurrentMediaTime()
    sv.contentView.scroll(to: p)
    sv.reflectScrolledClipView(sv.contentView)
    let t = CACurrentMediaTime()
    sv.viewport.display()
    lastDraw = CACurrentMediaTime() - t
    CATransaction.flush()
    return CACurrentMediaTime() - t
}

@MainActor
func load(_ url: URL) -> EditorDocument {
    let doc = try! EditorDocument.open(url: url)
    sv.show(doc)
    pump()
    frame(.zero)
    pump()
    return doc
}

/// Linhas esperadas pelos bytes: divide em "\n" e tira o "\r" antes do "\n".
func expectedLines(_ bytes: [UInt8]) -> [[UInt8]] {
    let parts = bytes.split(separator: 0x0A, omittingEmptySubsequences: false).map(Array.init)
    return parts.enumerated().map { i, p in i + 1 < parts.count && p.last == 0x0D ? Array(p.dropLast()) : p }
}

// ───── 1. Terminadores, CR isolado e caracteres compostos: integridade ─────
let compound = "família 👨\u{200D}👩\u{200D}👧, tom 👍\u{1F3FD}, bandeiras 🇧🇷🇵🇹, e\u{301}, hangul \u{1100}\u{1161}\u{11A8}, devanágari \u{0915}\u{094D}\u{0937}, 𐐀"
let cases: [(String, [UInt8])] = [
    ("LF", Array("linha 1\nlinha 2\n".utf8)),
    ("CRLF", Array("linha 1\r\nlinha 2\r\n".utf8)),
    ("misto e CR isolado", Array("a\nb\r\nc\rd\r".utf8)),
    ("compostos", Array("\(compound)\r\n\(compound)\n".utf8)),
    ("vazio", []),
    ("tabulação", Array("\tx\t\ty\n".utf8)),
]
for (name, bytes) in cases {
    let doc = load(write("c-\(name).txt", bytes))
    let want = expectedLines(bytes)
    let got = doc.visibleLines(first: 0, count: 100)
    check(got.map { Array($0.text.utf8) } == want, "\(name): texto das linhas visíveis byte a byte")
    let ax = sv.viewport
    check(ax.accessibilityNumberOfCharacters() == String(decoding: bytes, as: UTF8.self).utf16.count, "\(name): acessibilidade, número de caracteres")
    let all = ax.accessibilityString(for: NSRange(location: 0, length: ax.accessibilityNumberOfCharacters())) ?? "∅"
    check(Array(all.utf8) == bytes, "\(name): acessibilidade devolve o documento exato (terminadores e CR preservados)")
    var linesOK = true
    for l in 0..<doc.lineCount {
        let r = ax.accessibilityRange(forLine: l)
        if ax.accessibilityLine(for: r.location) != l { linesOK = false }
    }
    check(linesOK, "\(name): acessibilidade, linha ↔ intervalo (\(doc.lineCount) linhas)")
    check(sv.viewport.lastFrame.composedLines <= doc.lineCount, "\(name): desenhado (\(sv.viewport.lastFrame.composedLines) linhas compostas)")
}

// ───── 2. Linha de 100 mil caracteres: segmentos visíveis, integridade, largura ─────
let units = ["abc ", "ação ", "漢字 ", "🎉", "👨\u{200D}👩\u{200D}👧", "👍\u{1F3FD}", "🇧🇷", "e\u{301}", "\u{1100}\u{1161}\u{11A8}", "\u{0915}\u{094D}\u{0937}", "𐐀", "\r"]
var long = ""
var k = 0
while long.count < 100_000 { long += units[k % units.count]; k += 1 }
var shortLines = (0..<1000).map { "linha curta \($0)" }
shortLines[500] = long
let longBytes = Array((shortLines.joined(separator: "\n") + "\n").utf8)
let longDoc = load(write("longa.txt", longBytes))
let widthAtOpen = sv.viewport.knownTextWidth
check(widthAtOpen < 2000, "largura inicial estimada só pelas linhas vistas: \(Int(widthAtOpen)) pt")

// Integridade dos segmentos da linha longa.
var rebuilt = ""
var start = 0
var segCount = 0
var aligned = true
while let s = longDoc.segment(line: 500, start: start) {
    rebuilt += s.text
    segCount += 1
    if s.next != nil, String.Index(utf16Offset: rebuilt.utf16.count, in: long).samePosition(in: long) == nil { aligned = false }
    guard let n = s.next else { break }
    start = n
}
check(Array(rebuilt.utf8) == Array(long.utf8), "linha longa: \(segCount) segmentos concatenados = linha original byte a byte (\(long.count) caracteres, \(long.utf8.count) bytes)")
check(aligned, "linha longa: todos os cortes em fronteira de Character")

// Primeiro quadro com a linha longa na tela (x = 0).
let y500 = CGFloat(500) * sv.viewport.lineHeight - 200
let tFirst = frame(NSPoint(x: 0, y: y500))
let f0 = sv.viewport.lastFrame
check(f0.measuredSegments <= 3 && f0.composedSegments <= 3, "linha longa em x=0: \(f0.measuredSegments) segmentos medidos, \(f0.composedSegments) compostos de \(segCount) (não compõe a linha inteira)")
print("     primeiro quadro com a linha longa: \(ms(tFirst))")
pump()
let widthAfter = sv.viewport.knownTextWidth
check(widthAfter > widthAtOpen * 10, "largura cresceu ao ver a linha longa: \(Int(widthAtOpen)) → \(Int(widthAfter)) pt")

// Salto até o meio da linha: mede o prefixo dentro do orçamento, sem bloquear.
let midX = widthAfter / 2
var jumpFrames: [TimeInterval] = []
jumpFrames.append(frame(NSPoint(x: midX, y: y500)))
var deferrals = 0
while sv.viewport.lastFrame.deferred && deferrals < 500 {
    deferrals += 1
    pump()
    jumpFrames.append(frame(NSPoint(x: midX, y: y500)))
}
let fMid = sv.viewport.lastFrame
check(!fMid.deferred && fMid.composedSegments <= 3, "linha longa no meio: \(jumpFrames.count) quadros até medir o prefixo, \(fMid.composedSegments) segmentos desenhados")
print("     salto ao meio da linha: quadros \(percentiles(jumpFrames)); total \(ms(jumpFrames.reduce(0, +)))")

// Rolagem horizontal na linha longa.
var hFrames: [TimeInterval] = [], hDraw: [TimeInterval] = []
for i in 0..<200 { hFrames.append(frame(NSPoint(x: midX + CGFloat(i) * 120, y: y500), paced: true)); hDraw.append(lastDraw) }
pump()
print("     rolagem horizontal na linha longa a 60 Hz: desenho \(percentiles(hDraw)); desenho + envio \(percentiles(hFrames))")
check(sv.viewport.lastFrame.composedSegments <= 3, "rolagem horizontal: só segmentos visíveis compostos")

// A largura não diminui ao voltar para linhas curtas.
let widthBeforeBack = sv.viewport.knownTextWidth
frame(.zero)
pump()
check(sv.viewport.knownTextWidth >= widthBeforeBack && sv.spacer.frame.width >= widthBeforeBack, "largura não diminui ao voltar ao início")
let axLong = sv.viewport.accessibilityString(for: sv.viewport.accessibilityRange(forLine: 500)) ?? ""
check(Array(axLong.utf8) == Array((long + "\n").utf8), "acessibilidade: texto exato da linha longa com o terminador")

// ───── 3. Arquivo de 100 MiB: abertura e rolagem ─────
let line = "    let ação = \"漢字 🎉\"; // comentário com texto\r\n"
var big = [UInt8]()
big.reserveCapacity(100 << 20)
let lb = Array(line.utf8)
while big.count + lb.count <= 100 << 20 { big += lb }
let bigURL = write("grande.txt", big)
big = []
let t0 = CACurrentMediaTime()
let bigDoc = try! EditorDocument.open(url: bigURL)
let tOpen = CACurrentMediaTime() - t0
let t1 = CACurrentMediaTime()
sv.show(bigDoc)
let tFirstFrame = frame(.zero) + (CACurrentMediaTime() - t1)
print("     100 MiB: abrir \(ms(tOpen)); mostrar e primeiro quadro \(ms(tFirstFrame)); \(bigDoc.lineCount) linhas")
pump()
var vFrames: [TimeInterval] = [], vDraw: [TimeInterval] = []
for i in 0..<300 { vFrames.append(frame(NSPoint(x: 0, y: CGFloat(i) * 40), paced: true)); vDraw.append(lastDraw) }
print("     100 MiB, rolagem contínua a 60 Hz (40 pt por quadro): desenho \(percentiles(vDraw)); desenho + envio \(percentiles(vFrames))")
var jFrames: [TimeInterval] = [], jDraw: [TimeInterval] = []
let maxY = CGFloat(bigDoc.lineCount) * sv.viewport.lineHeight - 600
var rng = SystemRandomNumberGenerator()
for _ in 0..<300 { jFrames.append(frame(NSPoint(x: 0, y: CGFloat.random(in: 0...maxY, using: &rng)), paced: true)); jDraw.append(lastDraw) }
print("     100 MiB, saltos aleatórios a 60 Hz: desenho \(percentiles(jDraw)); desenho + envio \(percentiles(jFrames))")
var burst: [TimeInterval] = [], burstDraw: [TimeInterval] = []
for i in 0..<300 { burst.append(frame(NSPoint(x: 0, y: CGFloat(i) * 40))); burstDraw.append(lastDraw) }
print("     100 MiB, quadros seguidos sem intervalo (referência): desenho \(percentiles(burstDraw)); desenho + envio \(percentiles(burst))")
let lastFrameStats = sv.viewport.lastFrame
check(lastFrameStats.composedLines <= 45, "100 MiB: só as linhas visíveis compostas por quadro (\(lastFrameStats.composedLines))")
frame(NSPoint(x: 0, y: maxY))
let endLines = bigDoc.visibleLines(first: bigDoc.lineCount - 3, count: 3)
check(endLines.count == 3 && endLines.last?.text == "", "100 MiB: fim do documento alcançado (última linha vazia depois da quebra final)")
func p95(_ v: [TimeInterval]) -> TimeInterval { v.sorted()[v.count * 95 / 100] }
check(p95(vFrames) < 1.0 / 60 && p95(jFrames) < 1.0 / 60 && p95(hFrames) < 1.0 / 60, "rolagem a 60 Hz: p95 de desenho + envio abaixo de 16,7 ms (vertical \(ms(p95(vFrames))), saltos \(ms(p95(jFrames))), horizontal \(ms(p95(hFrames))))")

window.close()
print("\nE4: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
