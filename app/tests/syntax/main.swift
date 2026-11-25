// Bloco 6, S2: destaque de sintaxe na janela real (TextViewport, camadas, núcleo).
//
// - Pixels: a tela (camadas, glifos pintados por categoria) é comparada com um desenho
//   de referência independente (um contexto, `CTLineDraw` de linhas compostas com a cor
//   de cada trecho como atributo, estilos pedidos ao núcleo), nas aparências clara e
//   escura, em linhas comuns, CRLF, tabulação, acentos e numa linha longa segmentada.
// - R4: durante a composição (texto marcado) e a digitação, nenhuma cor some nem pisca:
//   a cada quadro, antes do resultado novo chegar, os glifos continuam com a categoria
//   (deslocada); a tela da composição só difere da do texto confirmado nos sublinhados.
// - Transições completo ↔ janela ↔ desligado durante a digitação (orçamento injetado e
//   o limite real de 4,1 MiB), aviso na barra, proteção por latência e o temporizador
//   da nova tentativa; Salvar como liga e desliga o destaque.

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-b6-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }

func write(_ name: String, _ text: String) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data(text.utf8).write(to: url)
    return url
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor
func pump(_ seconds: Double = 0.02) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

@MainActor
func openController(_ url: URL) -> (DocumentWindowController, TextViewport, EditorDocument) {
    let wc = DocumentWindowController()
    wc.open(url: url)
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    pump()
    return (wc, vp, vp.document!)
}

/// Espera o destaque terminar (nada agendado nem em andamento) e desenha.
@MainActor
func settle(_ vp: TextViewport, timeout: Double = 20) {
    let end = Date().addingTimeInterval(timeout)
    pump()
    while let s = vp.syntax, !s.isIdle, Date() < end { pump(0.005) }
    pump()
    draw(vp)
}

@MainActor
func draw(_ vp: TextViewport) { vp.displayIfNeeded(); CATransaction.flush() }

/// Categoria de estilo de cada glifo desenhado na linha `line` (pelas camadas).
@MainActor
func glyphStyles(_ vp: TextViewport, line: Int) -> [UInt8: Int] {
    // Um glifo perto da borda entre dois ladrilhos aparece nos dois (folga da tinta):
    // conta cada posição uma vez.
    var seen: [CGFloat: UInt8] = [:]
    for (k, l) in vp.tileLayers where k.line == line && !l.isHidden {
        if case .tile(let p)? = l.content { for r in p.runs { for pos in r.positions { seen[pos.x] = r.style } } }
    }
    var out: [UInt8: Int] = [:]
    for st in seen.values { out[st, default: 0] += 1 }
    return out
}

/// Categorias com cor nos glifos das linhas visíveis.
@MainActor
func visibleColors(_ vp: TextViewport) -> Set<UInt8> {
    var out = Set<UInt8>()
    for (_, l) in vp.tileLayers where !l.isHidden {
        if case .tile(let p)? = l.content { for r in p.runs where r.style != 0 { out.insert(r.style) } }
    }
    return out
}

// ───── Captura e referência ─────

@MainActor
func screenPixels(_ v: NSView) -> [UInt8]? {
    guard let layer = v.layer else { return nil }
    let scale = v.window?.backingScaleFactor ?? 2
    let w = Int(v.bounds.width * scale), h = Int(v.bounds.height * scale)
    guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.scaleBy(x: scale, y: scale)
    if layer.contentsAreFlipped() { ctx.translateBy(x: 0, y: v.bounds.height); ctx.scaleBy(x: 1, y: -1) }
    layer.render(in: ctx)
    return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
}

final class PaintLayer: CALayer {
    nonisolated(unsafe) var paint: ((CGContext) -> Void)?
    override func draw(in ctx: CGContext) {
        if !contentsAreFlipped() { ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1) }
        paint?(ctx)
    }
    override func action(forKey event: String) -> CAAction? { nil }
}

/// Linha composta como a view compõe, com a cor de cada trecho como atributo (caminho
/// independente do das camadas: `CTLineDraw` pinta cada run com a cor dele).
@MainActor
func coloredLine(_ vp: TextViewport, _ text: String, _ styles: StyleRuns, palette: [CGColor]?) -> CTLine {
    let shown = text.replacingOccurrences(of: "\r", with: "\u{240D}")
    let para = NSMutableParagraphStyle()
    para.tabStops = []
    para.defaultTabInterval = 4 * vp.advance
    let s = NSMutableAttributedString(string: shown, attributes: [.font: vp.font, .paragraphStyle: para,
                                                                  NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
    if let palette {
        // Cor explícita em todo o texto: com "cor do contexto", o `CTLineDraw` herdaria a
        // cor do trecho colorido anterior.
        let all = NSRange(location: 0, length: (shown as NSString).length)
        s.removeAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String), range: all)
        s.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: palette[0], range: all)
        var i = 0
        while i + 2 < styles.count {
            let r = NSRange(location: Int(styles[i]), length: Int(styles[i + 1]))
            let st = Int(styles[i + 2])
            if st > 0, st < palette.count, NSMaxRange(r) <= all.length {
                s.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: palette[st], range: r)
            }
            i += 3
        }
    }
    return CTLineCreateWithAttributedString(s)
}

/// Referência: fundo, texto colorido (estilos pedidos ao núcleo), cursor e margem.
/// `colored: false` desenha sem cores (controle: a comparação enxerga as cores).
@MainActor
func referencePixels(_ vp: TextViewport, colored: Bool = true) -> [UInt8]? {
    guard let doc = vp.document, let root = vp.layer else { return nil }
    let scale = vp.window?.backingScaleFactor ?? 2
    let w = Int(vp.bounds.width * scale), h = Int(vp.bounds.height * scale)
    var bg: CGColor!, fg: CGColor!, num: CGColor!, sep: CGColor!, palette: [CGColor] = []
    vp.effectiveAppearance.performAsCurrentDrawingAppearance {
        bg = NSColor.textBackgroundColor.cgColor; fg = NSColor.textColor.cgColor
        num = NSColor.secondaryLabelColor.cgColor; sep = NSColor.separatorColor.cgColor
        palette = (0..<SyntaxPalette.count).map { SyntaxPalette.color($0)?.cgColor ?? NSColor.textColor.cgColor }
    }
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.scaleBy(x: scale, y: scale)
    if root.contentsAreFlipped() { ctx.translateBy(x: 0, y: vp.bounds.height); ctx.scaleBy(x: 1, y: -1) }
    for phase in 0..<3 {
        let pl = PaintLayer()
        pl.frame = vp.bounds
        pl.contentsScale = scale
        pl.isOpaque = phase == 0
        pl.paint = { ctx in MainActor.assumeIsolated { paintReference(vp, doc, ctx, phase: phase, bg: bg, fg: fg, num: num, sep: sep, palette: colored ? palette : nil) } }
        root.addSublayer(pl)
        pl.setNeedsDisplay()
        pl.displayIfNeeded()
        pl.render(in: ctx)
        pl.removeFromSuperlayer()
    }
    return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
}

@MainActor
func paintReference(_ vp: TextViewport, _ doc: EditorDocument, _ ctx: CGContext, phase: Int, bg: CGColor, fg: CGColor, num: CGColor, sep: CGColor, palette: [CGColor]?) {
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    if phase == 0 { ctx.setFillColor(bg); ctx.fill(vp.bounds); return }
    ctx.clear(vp.bounds)
    let scrollX = vp.frame.minX, scrollY = vp.frame.minY, lh = vp.lineHeight
    let first = max(0, Int(floor(scrollY / lh)))
    let count = Int(ceil(vp.bounds.height / lh)) + 1
    let lines = doc.visibleLines(first: first, count: count)
    let styles = doc.syntaxLines(first: first, count: count, maxBytes: 1 << 20)
    let originX = vp.gutterWidth + vp.textInset - scrollX
    let viewRight = scrollX + vp.bounds.width - vp.gutterWidth
    var all: [Int: [(CTLine, CGFloat, Int, String)]] = [:]
    for vl in lines {
        if vl.isComplete && vl.utf16Length <= TextViewport.segmentThreshold {
            all[vl.index] = [(coloredLine(vp, vl.text, styles[vl.index] ?? [], palette: palette), 0, 0, vl.text)]
            continue
        }
        var out: [(CTLine, CGFloat, Int, String)] = []
        var x: CGFloat = 0, start = 0
        while let seg = doc.segment(line: vl.index, start: start) {
            let ct = coloredLine(vp, seg.text, doc.syntaxRuns(line: vl.index, from: seg.start, to: seg.start + seg.text.utf8.count), palette: palette)
            out.append((ct, x, seg.start, seg.text))
            x += TextViewport.width(ct)
            guard let n = seg.next, x <= viewRight + 4096 else { break }
            start = n
        }
        all[vl.index] = out
    }
    if phase == 1 {
        for vl in lines {
            for p in all[vl.index]! {
                ctx.setFillColor(fg)
                ctx.textPosition = CGPoint(x: originX + p.1, y: CGFloat(vl.index) * lh - scrollY + vp.ascent)
                CTLineDraw(p.0, ctx)
            }
        }
        return
    }
    let sel = doc.selection
    ctx.setFillColor(fg)
    if sel.isEmpty, vp.caretOn, vp.window?.firstResponder === vp, let vl = lines.first(where: { sel.head >= $0.startByte && sel.head <= $0.startByte + $0.byteLength }),
       let p = all[vl.index]!.last(where: { $0.2 <= sel.head - vl.startByte }) {
        let x = p.1 + CTLineGetOffsetForStringIndex(p.0, TextViewport.utf16Offset(in: p.3, byteOffset: sel.head - vl.startByte - p.2), nil)
        ctx.fill(CGRect(x: floor(originX + x), y: CGFloat(vl.index) * lh - scrollY, width: 1.5, height: lh))
    }
    ctx.setFillColor(bg)
    ctx.fill(CGRect(x: 0, y: 0, width: vp.gutterWidth, height: vp.bounds.height))
    ctx.setFillColor(sep)
    ctx.fill(CGRect(x: vp.gutterWidth - 1, y: 0, width: 1, height: vp.bounds.height))
    ctx.setFillColor(num)
    for vl in lines {
        let n = vp.compose(String(vl.index + 1))
        ctx.textPosition = CGPoint(x: vp.gutterWidth - vp.textInset - 4 - TextViewport.width(n), y: CGFloat(vl.index) * lh - scrollY + vp.ascent)
        CTLineDraw(n, ctx)
    }
}

/// Pixels diferentes e maior diferença de canal entre duas imagens.
func compare(_ a: [UInt8], _ b: [UInt8]) -> (Int, Int) {
    var differing = 0, worst = 0
    for i in stride(from: 0, to: min(a.count, b.count), by: 4) {
        var d = 0
        for c in 0..<4 { d = max(d, abs(Int(a[i + c]) - Int(b[i + c]))) }
        if d > 0 { differing += 1; worst = max(worst, d) }
    }
    return (differing, worst)
}

@MainActor
func matchesReference(_ vp: TextViewport, _ what: String) {
    vp.blinkTimer?.invalidate()
    vp.caretOn = true
    vp.needsDisplay = true
    draw(vp)
    guard let shown = screenPixels(vp), let ref = referencePixels(vp), let plain = referencePixels(vp, colored: false), shown.count == ref.count else {
        check(false, what + ": sem imagem"); return
    }
    let (differing, worst) = compare(shown, ref)
    if worst > 1, let out = ProcessInfo.processInfo.environment["ORKA_DUMP"] {
        let scale = vp.window?.backingScaleFactor ?? 2
        let w = Int(vp.bounds.width * scale), h = shown.count / 4 / w
        for (name, px) in [("tela", shown), ("ref", ref)] {
            var copy = px
            let img = copy.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()! }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(what.replacingOccurrences(of: " ", with: "_"))-\(name).png"))
        }
    }
    let (vsPlain, _) = compare(shown, plain)
    // Tolerância de 1 nível (como na bateria do R3); o controle sem cores tem de diferir.
    check(worst <= 1 && vsPlain > 0, what + ": tela = referência colorida (\(differing) pixels diferentes de \(shown.count / 4), maior diferença \(worst) de 255; \(vsPlain) pixels diferem da referência sem cores)")
}

// ═════ 1. Pixels: aparências clara e escura ═════

let rustSample = """
// Comentário com acentos: ação, 漢字
#[derive(Debug)]
struct Ponto<'a> { nome: &'a str, x: f64 }\r
fn main() {
\tlet s = "olá \\n mundo"; let n = 0x1F + 42;
    let p = Ponto { nome: "p", x: 1.5e3 };
    println!("{} {}", s, p.nome); // fim
}

""" + (1...60).map { "const C\($0): u32 = \($0); // linha \($0)" }.joined(separator: "\n") + "\n"

let (wc1, vp1, doc1) = openController(write("amostra.rs", rustSample))
settle(vp1)
check(vp1.syntax != nil && doc1.highlightMode == .complete, "B6 arquivo .rs: destaque ligado, modo completo")
check(wc1.syntaxLabel.isHidden && wc1.syntaxLabel.stringValue.isEmpty, "B6 modo completo: nenhum aviso na barra")
let styled1 = glyphStyles(vp1, line: 4)
check((styled1[2] ?? 0) == 6 && (styled1[3] ?? 0) == 12 && (styled1[4] ?? 0) == 2 && (styled1[6] ?? 0) == 6, "B6 linha 4: palavras-chave, string, escape e literais numéricos (constante) com categoria nas camadas (\(styled1))")
vp1.applySelection(.caret(3))
wc1.window?.appearance = NSAppearance(named: .aqua)
settle(vp1)
matchesReference(vp1, "B6 aparência clara")
wc1.window?.appearance = NSAppearance(named: .darkAqua)
pump(); settle(vp1)
matchesReference(vp1, "B6 aparência escura")
// Cores resolvidas diferentes nas duas aparências (a tabela tem variantes).
var lightKw: CGColor!, darkKw: CGColor!
NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { lightKw = SyntaxPalette.color(2)!.cgColor }
NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { darkKw = SyntaxPalette.color(2)!.cgColor }
check(lightKw != darkKw, "B6 paleta com variantes clara e escura")
// Contraste mínimo de 4,5:1 sobre o fundo do texto, nas duas aparências.
func luminance(_ c: CGColor) -> Double {
    let cc = c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)!.components!
    func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin(cc[0]) + 0.7152 * lin(cc[1]) + 0.0722 * lin(cc[2])
}
var worstContrast = 99.0
for name in [NSAppearance.Name.aqua, .darkAqua] {
    NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
        let bgL = luminance(NSColor.textBackgroundColor.cgColor)
        for st in 1..<SyntaxPalette.count {
            guard let c = SyntaxPalette.color(st) else { continue }
            let l = luminance(c.cgColor)
            worstContrast = min(worstContrast, (max(l, bgL) + 0.05) / (min(l, bgL) + 0.05))
        }
    }
}
check(worstContrast >= 4.5, String(format: "B6 contraste das cores ≥ 4,5:1 nas duas aparências (pior %.2f:1)", worstContrast))
wc1.window?.appearance = NSAppearance(named: .aqua)
pump(); settle(vp1)
// Rolagem: linhas que entram na tela chegam com cor depois do resultado.
let clip1 = vp1.scrollView!.contentView
clip1.scroll(to: NSPoint(x: 0, y: 40 * vp1.lineHeight))
vp1.scrollView!.reflectScrolledClipView(clip1)
settle(vp1)
matchesReference(vp1, "B6 depois de rolar")

// Arquivo .txt com o mesmo texto: sem destaque, sem cores.
let (wcT, vpT, _) = openController(write("amostra.txt", rustSample))
settle(vpT)
check(vpT.syntax == nil && glyphStyles(vpT, line: 4).keys.allSatisfy { $0 == 0 }, "B6 arquivo .txt: sem destaque")
wcT.window?.close()

// Linha longa (100 mil caracteres, segmentada, R1), rolada até o meio.
let longLine = "fn f() { " + String(repeating: "g(\"ação\", 12); ", count: 6_700) + "}"
let (wcL, vpL, docL) = openController(write("longa.rs", "// antes\n" + longLine + "\n// depois\n"))
settle(vpL)
let clipL = vpL.scrollView!.contentView
let midX = (vpL.scrollView!.documentView!.frame.width) / 2
clipL.scroll(to: NSPoint(x: max(0, midX), y: 0))
vpL.scrollView!.reflectScrolledClipView(clipL)
for _ in 0..<50 { settle(vpL, timeout: 1); if vpL.lastFrame.deferred == false { break } }
check(docL.highlightMode == .complete && !(glyphStyles(vpL, line: 1)[3] ?? 0 == 0), "B6 linha longa rolada: segmentos visíveis com cor")
matchesReference(vpL, "B6 linha de 100 mil caracteres, segmentos no meio")
wcL.window?.close()

// ═════ 2. R4: composição e digitação sem perder cor nem piscar ═════

let noRange = NSRange(location: NSNotFound, length: 0)
@MainActor func clauses(_ parts: [(String, Bool)]) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for (i, (t, active)) in parts.enumerated() {
        out.append(NSAttributedString(string: t, attributes: [.markedClauseSegment: i, .underlineStyle: active ? NSUnderlineStyle.thick.rawValue : NSUnderlineStyle.single.rawValue]))
    }
    return out
}

let r4Text = "fn main() {\n    let s = \"texto\"; let n = 42; // nota\n}\n"
let (wcR, vpR, docR) = openController(write("r4.rs", r4Text))
settle(vpR)
let line1 = "    let s = \"texto\"; let n = 42; // nota"
let baseStyles = glyphStyles(vpR, line: 1)
check((baseStyles[2] ?? 0) == 6 && (baseStyles[3] ?? 0) == 7 && (baseStyles[6] ?? 0) == 2 && (baseStyles[1] ?? 0) == 7, "B6 R4 linha de partida com palavra-chave, string, número e comentário (\(baseStyles))")
// Dentro da string, entre "tex" e "to": japonês com segmentos, quadro a quadro, sem
// esperar o resultado (nenhum pedido sai durante a composição: o documento não muda).
let insideString = r4Text.utf8.count - "}\n".utf8.count - line1.utf8.count - 1 + line1.utf8.distance(from: line1.utf8.startIndex, to: line1.range(of: "to\"")!.lowerBound)
vpR.applySelection(.caret(insideString)); draw(vpR)
var r4Frames = 0, r4Lost = 0
var r4Detail = ""
@MainActor func r4Check(_ marked: Int, _ step: String) {
    let st = glyphStyles(vpR, line: 1)
    r4Frames += 1
    // Palavras-chave, números e comentário iguais; a string cresce com o texto marcado.
    if st[2] != baseStyles[2] || st[6] != baseStyles[6] || st[1] != baseStyles[1] || st[3] != (baseStyles[3] ?? 0) + marked {
        r4Lost += 1
        r4Detail += " [\(step): \(st)]"
    }
}
let requestsBefore = vpR.syntax!.requests
for (s, n) in [("n", 1), ("に", 1), ("にh", 2), ("にほ", 2), ("にほn", 3), ("にほん", 3)] {
    vpR.setMarkedText(s, selectedRange: NSRange(location: n, length: 0), replacementRange: noRange)
    draw(vpR)
    r4Check(s.utf16.count, s)
}
vpR.setMarkedText(clauses([("日本", true), ("語", false)]), selectedRange: NSRange(location: 0, length: 2), replacementRange: noRange)
draw(vpR); r4Check(3, "日本語")
pump(0.05); draw(vpR); r4Check(3, "日本語, depois de um ciclo")
check(vpR.syntax!.requests == requestsBefore, "B6 R4 composição não muda o documento nem pede destaque")
// Tela durante a composição = tela do texto confirmado (com destaque), menos sublinhados.
vpR.blinkTimer?.invalidate(); vpR.caretOn = true; vpR.needsDisplay = true; draw(vpR)
let composingPx = screenPixels(vpR)!
var confirmed = Array(r4Text.utf8); confirmed.insert(contentsOf: Array("日本語".utf8), at: insideString)
let (wcC, vpC, _) = openController(write("r4-confirmado.rs", String(decoding: confirmed, as: UTF8.self)))
settle(vpC)
vpC.applySelection(.caret(insideString)); vpC.blinkTimer?.invalidate(); vpC.caretOn = true; vpC.needsDisplay = true; draw(vpC)
let confirmedPx = screenPixels(vpC)!
let scaleR = Int(vpR.window!.backingScaleFactor), wR = Int(vpR.bounds.width) * scaleR
var outsideR = 0, insideR = 0, insideTopR = Int.max
for i in stride(from: 0, to: min(composingPx.count, confirmedPx.count), by: 4) {
    var d = 0
    for c in 0..<4 { d = max(d, abs(Int(composingPx[i + c]) - Int(confirmedPx[i + c]))) }
    guard d > 1 else { continue }
    let y = (i / 4) / wR
    let lineTop = Int(vpR.lineHeight) * scaleR, lineBottom = 2 * Int(vpR.lineHeight) * scaleR
    if y >= lineTop && y < lineBottom && y > lineTop + Int(vpR.ascent - 1) * scaleR { insideR += 1; insideTopR = min(insideTopR, y) } else { outsideR += 1 }
}
check(outsideR == 0 && insideR > 0, "B6 R4 tela da composição = tela do texto confirmado e destacado, menos os sublinhados (\(insideR) pixels abaixo da linha de base; \(outsideR) fora)")
wcC.window?.close()
// Confirmar: o texto entra no núcleo, que desloca os estilos; o quadro seguinte (antes
// do resultado novo) mantém as cores.
vpR.insertText("日本語", replacementRange: noRange); draw(vpR)
r4Check(3, "confirmado, antes do resultado")
settle(vpR)
r4Check(3, "confirmado, depois do resultado")
// Digitação comum: a cada tecla, antes do resultado, nenhuma cor some.
for ch in "abc" {
    vpR.insertText(String(ch), replacementRange: noRange); draw(vpR)
    r4Check(3 + (Array("abc").firstIndex(of: ch)! + 1), "tecla \(ch)")
}
settle(vpR)
r4Check(6, "digitação, depois do resultado")
// Depois de uma palavra-chave (fim de trecho): o texto digitado herda o estilo até o
// resultado; depois, o núcleo decide ("letx" não é palavra-chave).
check(r4Lost == 0, "B6 R4: \(r4Frames) quadros na composição e na digitação, nenhum com cor perdida\(r4Detail)")
// Cancelar a composição: nada muda, as cores ficam.
vpR.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange); draw(vpR)
vpR.unmarkText(); draw(vpR)
let afterCancel = glyphStyles(vpR, line: 1)
check(afterCancel[2] == baseStyles[2] && afterCancel[1] == baseStyles[1], "B6 R4 composição cancelada ou confirmada sem nada: cores mantidas")
wcR.window?.close()

// ═════ 3. Transições de modo durante a digitação ═════

/// Liga o destaque com um orçamento injetado (biblioteca compilada com `fault-injection`).
@MainActor
func inject(_ vp: TextViewport, _ wc: DocumentWindowController, complete: Int, window: Int, slowMs: UInt64 = 60_000, retryMs: UInt64 = 2_000) {
    let doc = vp.document!
    let worker = doc.enableSyntax { core in
        core.enableSyntaxWithBudget(fileName: "x.rs", budget: InjectedHighlightBudget(completeLimit: UInt64(complete), windowLimit: UInt64(window), slowReparseMillis: slowMs, retryIdleMillis: retryMs, retryIdleMaxMillis: 60_000, retryResetAfterMillis: 60_000))
    }!
    vp.syntax?.stop()
    vp.syntax = SyntaxHighlighting(worker: worker, document: doc, view: vp)
    vp.styleCache.removeAll()
    vp.segmentStyleCache.removeAll()
    vp.syntax?.onModeChange = { [weak wc] in wc?.refreshSyntaxNotice() }
    vp.syntax?.schedule()
    settle(vp)
}

let rustLines = (1...400).map { "let v\($0) = \"texto \($0)\"; // linha \($0)" }.joined(separator: "\n") + "\n"
let rustFile = "fn main() {\n" + rustLines + "}\n"
let (wcM, vpM, docM) = openController(write("modos.rs", rustFile))
let size = rustFile.utf8.count
// Completo até size + 100; janela até size + 400.
inject(vpM, wcM, complete: size + 100, window: size + 400)
vpM.applySelection(.caret("fn main() {\n".utf8.count + 3)); draw(vpM)
check(docM.highlightMode == .complete && wcM.syntaxLabel.isHidden, "B6 transição: começa no modo completo, sem aviso")
var modesSeen: [HighlightModeKind] = []
var colorlessFrames = 0
var framesM = 0
/// Digita `n` teclas, uma por quadro, com os resultados chegando entre elas; conta os
/// quadros em que as linhas visíveis ficam sem cor (fora do modo desligado).
@MainActor func typeKeys(_ n: Int, _ text: String = "x") {
    for _ in 0..<n {
        vpM.insertText(text, replacementRange: noRange)
        draw(vpM)
        pump(0.01)
        draw(vpM)
        framesM += 1
        if let m = docM.highlightMode, modesSeen.last != m { modesSeen.append(m) }
        let styled = (0..<6).reduce(0) { acc, l in acc + glyphStyles(vpM, line: l).filter { $0.key != 0 }.values.reduce(0, +) }
        if docM.highlightMode != .offTooLarge && docM.highlightMode != nil && styled == 0 { colorlessFrames += 1 }
    }
    settle(vpM)
}
typeKeys(150)
check(modesSeen.first == .complete && modesSeen.contains(.windowTooLarge) && docM.highlightMode == .windowTooLarge, "B6 transição completo → janela durante a digitação (\(modesSeen))")
check(wcM.syntaxLabel.stringValue.contains("arquivo grande") && !wcM.syntaxLabel.isHidden, "B6 janela: aviso na barra (“\(wcM.syntaxLabel.stringValue)”)")
typeKeys(300)
check(docM.highlightMode == .offTooLarge && wcM.syntaxLabel.stringValue.contains("desligado"), "B6 transição janela → desligado durante a digitação, com aviso (“\(wcM.syntaxLabel.stringValue)”)")
check(glyphStyles(vpM, line: 1).keys.allSatisfy { $0 == 0 }, "B6 desligado: sem cores (e sem cor velha)")
// Desfazer tudo: abaixo de 90% dos limites, volta à janela e ao completo.
while docM.canUndo { _ = vpM.document!.undo().map { vpM.didChange($0) } }
settle(vpM)
check(docM.contents == Data(rustFile.utf8) && docM.highlightMode == .offTooLarge && wcM.syntaxLabel.stringValue.contains("desligado"), "B6 desfazer até o original: abaixo do limite da janela, mas acima de 90% dele — continua desligado, com aviso (histerese)")
// Apagar um quinto do texto (abaixo de 90% dos dois limites): volta ao modo completo.
let cut = rustFile.utf8.count / 5
vpM.applySelection(TextSelection(anchor: 12, head: 12 + cut)); draw(vpM)
vpM.deleteBackward(nil); settle(vpM)
check(docM.highlightMode == .complete && wcM.syntaxLabel.isHidden && !visibleColors(vpM).isEmpty, "B6 encolher abaixo de 90%: volta ao modo completo, com cores e sem aviso")
check(colorlessFrames == 0, "B6 nenhum quadro sem cor nos modos completo e janela durante a digitação (\(framesM) quadros)")

// Latência: todo reparse incremental "lento" (limite 0 ms), nova tentativa em 300 ms.
inject(vpM, wcM, complete: 1 << 30, window: 1 << 31 - 1, slowMs: 0, retryMs: 300)
modesSeen = []
typeKeys(8)
check(modesSeen.contains(.windowSlow) && docM.highlightMode == .windowSlow, "B6 latência: 5 reparses lentos levam à janela durante a digitação (\(modesSeen))")
check(wcM.syntaxLabel.stringValue.contains("lenta") && vpM.syntax!.retryArmed, "B6 latência: aviso na barra e temporizador armado")
let retriesBefore = vpM.syntax!.retries
pump(0.2)
check(docM.highlightMode == .windowSlow && vpM.syntax!.retries == retriesBefore, "B6 latência: antes do tempo ocioso, continua na janela")
let endRetry = Date().addingTimeInterval(3)
while docM.highlightMode != .complete && Date() < endRetry { pump(0.02) }
settle(vpM)
check(docM.highlightMode == .complete && vpM.syntax!.retries == retriesBefore + 1 && wcM.syntaxLabel.isHidden, "B6 latência: depois de 300 ms ocioso, o temporizador faz a nova tentativa e volta ao completo, sem aviso")
check(!visibleColors(vpM).isEmpty, "B6 latência: cores no modo completo de novo")
// Digitar reinicia a contagem: com teclas a cada 100 ms, nenhuma tentativa.
typeKeys(6)
let retriesMid = vpM.syntax!.retries
for _ in 0..<6 { vpM.insertText("y", replacementRange: noRange); draw(vpM); pump(0.1) }
check(vpM.syntax!.retries == retriesMid, "B6 latência: digitando a cada 100 ms, a nova tentativa espera (temporizador reiniciado)")
wcM.window?.close()

// Limite real de 4,1 MiB (orçamento padrão): passar do limite digitando.
let limit = (192 << 20) / 47
var big = "fn main() {\n"
let unit = "    let x: u32 = 1; // comentário simples\n"
while big.utf8.count + unit.utf8.count < limit - 20 { big += unit }
big += "}\n"
let (wcB, vpB, docB) = openController(write("limite.rs", big))
settle(vpB, timeout: 30)
check(docB.highlightMode == .complete, "B6 limite real: \(big.utf8.count) bytes, modo completo")
vpB.applySelection(.caret(20)); draw(vpB)
let toCross = limit - big.utf8.count + 30
for _ in 0..<toCross { vpB.insertText("z", replacementRange: noRange); draw(vpB); pump(0.005) }
settle(vpB, timeout: 30)
check(docB.highlightMode == .windowTooLarge && !visibleColors(vpB).isEmpty && wcB.syntaxLabel.stringValue.contains("arquivo grande"),
      "B6 limite real: passou de 4,1 MiB digitando → janela, com cores e aviso")
for _ in 0..<40 { vpB.deleteBackward(nil); draw(vpB); pump(0.005) } // fica entre 90% e 100%
settle(vpB, timeout: 30)
check(docB.highlightMode == .windowTooLarge, "B6 limite real: voltar abaixo do limite, acima de 90%, continua na janela (histerese)")
wcB.window?.close()

// ═════ 4. Salvar como, documento novo ═════

let (wcS, vpS, _) = openController(write("salvar.rs", "fn main() {}\n"))
settle(vpS)
check(vpS.syntax != nil, "B6 .rs aberto: destaque ligado")
var savedOK = false
wcS.saveAs(url: dir.appendingPathComponent("salvar.txt")) { savedOK = $0 }
settle(vpS)
check(savedOK && vpS.syntax == nil && glyphStyles(vpS, line: 0).keys.allSatisfy { $0 == 0 }, "B6 Salvar como .txt: destaque desligado, sem cores")
wcS.saveAs(url: dir.appendingPathComponent("salvar2.rs")) { savedOK = $0 }
settle(vpS)
check(savedOK && vpS.syntax != nil && !(glyphStyles(vpS, line: 0)[2] ?? 0 == 0), "B6 Salvar como .rs: destaque ligado de novo")
wcS.window?.close()
let wcN = DocumentWindowController()
wcN.loadUntitled(name: "Sem título")
check(wcN.textView.viewport.syntax == nil, "B6 documento novo sem nome: sem destaque")

print("\nB6 (S2): \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
