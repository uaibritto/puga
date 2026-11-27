// Bloco 8, RB3: digitação durante enxurrada com o explorador na tela.
//
// Alterna rodadas (A, B, A, B, A, B):
//   A: digitação num documento solto, sem projeto aberto (o comportamento de antes);
//   B: digitação num arquivo do projeto, na janela com a barra lateral, com uma pasta
//      expandida recebendo 50 mil arquivos novos durante a digitação (FSEvents, releitura,
//      ordenação e aplicação na árvore).
// Cada tecla (60 Hz): edição, desenho e envio ao servidor de janelas, como o banco E5.
// Mede também o atraso da tecla em relação ao horário previsto (uma pausa da thread
// principal atrasa a tecla seguinte) e a maior pausa do laço principal.
// Relata p50, p95, p99. Critério RB3: digitação p99 equivalente à rodada A e nenhuma pausa
// acima de 100 ms. A equivalência é comparada pelos números; o teste só reprova a pausa.

import AppKit
import Darwin
import QuartzCore

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) {
    if ok { print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

func pct(_ v: [Double], _ p: Double) -> Double {
    let s = v.sorted()
    return s[min(s.count - 1, max(0, Int((p * Double(s.count)).rounded(.up)) - 1))] * 1000
}
func line(_ v: [Double]) -> String {
    String(format: "p50 %6.2f  p95 %6.2f  p99 %6.2f  máx %6.2f ms", pct(v, 0.5), pct(v, 0.95), pct(v, 0.99), (v.max() ?? 0) * 1000)
}

@MainActor
func waitUntil(_ timeout: Double = 10, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    return cond()
}
@MainActor
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func touch(_ path: String) { close(open(path, O_CREAT | O_WRONLY, 0o644)) }

setvbuf(stdout, nil, _IOLBF, 0)
let fm = FileManager.default
let tmp = NSTemporaryDirectory() + "orka-rb3-\(getpid())"
try? fm.removeItem(atPath: tmp)
try! fm.createDirectory(atPath: tmp + "/projeto/src", withIntermediateDirectories: true)
let base = String(cString: realpath(tmp, nil)!)
defer { try? fm.removeItem(atPath: base) }
let text = String(repeating: "fn exemplo() { let x = 1; }\n", count: 2_000)
try! Data(text.utf8).write(to: URL(fileURLWithPath: base + "/solto.rs"))
try! Data(text.utf8).write(to: URL(fileURLWithPath: base + "/projeto/src/main.rs"))

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
delegate.recoveryDirectory = URL(fileURLWithPath: base + "/Recovery")
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
delegate.presentAlert = { _ in }
delegate.noteRecent = { _ in }
// Valores do app (provisórios, ProjectExplorerProvisional): a medição usa o que o app usa.
for wc in delegate.controllers { wc.window?.close() }
spin(0.05)

let stormSize = Int(ProcessInfo.processInfo.environment["ORKA_STORM"] ?? "") ?? 50_000
let keys = 300

struct Round { var keyTotal: [Double] = []; var lateness: [Double] = []; var maxGap = 0.0 }

/// Digita `keys` teclas a 60 Hz em `wc`, medindo cada uma e o laço principal.
@MainActor
func type(in wc: DocumentWindowController) -> Round {
    let vp = wc.textView.viewport
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(vp)
    vp.applySelection(.caret(0))
    vp.display(); CATransaction.flush()
    var r = Round()
    var lastTick = CACurrentMediaTime()
    let ticker = Timer(timeInterval: 0.001, repeats: true) { _ in
        MainActor.assumeIsolated {
            let now = CACurrentMediaTime()
            r.maxGap = max(r.maxGap, now - lastTick); lastTick = now
        }
    }
    RunLoop.main.add(ticker, forMode: .common)
    let chars = Array("abcdefghij klmnopqrst ")
    var scheduled = CACurrentMediaTime() + 1.0 / 60
    for i in 0..<(keys + 20) {
        let wait = scheduled - CACurrentMediaTime()
        if wait > 0 { RunLoop.main.run(until: Date().addingTimeInterval(wait)) }
        let t0 = CACurrentMediaTime()
        vp.insertText(String(chars[i % chars.count]), replacementRange: NSRange(location: NSNotFound, length: 0))
        vp.displayIfNeeded()
        CATransaction.flush()
        let t1 = CACurrentMediaTime()
        if i >= 20 {
            r.keyTotal.append(t1 - t0)
            r.lateness.append(max(0, t0 - scheduled))
        }
        scheduled = max(scheduled + 1.0 / 60, t1) // não acumula atraso: a próxima tecla segue a cadência
    }
    spin(0.02)
    ticker.invalidate()
    return r
}

var roundsA: [Round] = [], roundsB: [Round] = []
var loose: DocumentWindowController?
var projectWindow: DocumentWindowController?
var editor: DocumentWindowController?

for round in 1...3 {
    // ── A: documento solto, sem projeto aberto ──
    loose = delegate.open(url: URL(fileURLWithPath: base + "/solto.rs"))
    spin(0.3)
    let a = type(in: loose!)
    roundsA.append(a)
    loose?.window?.close(); loose = nil
    spin(0.2)
    fflush(stdout)
    print(String(format: "rodada %d A (sem projeto):   tecla %@ · maior pausa %.1f ms", round, line(a.keyTotal), a.maxGap * 1000))

    // ── B: projeto aberto, pasta expandida recebendo a enxurrada ──
    let dir = base + "/projeto/enx\(round)"
    try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    if projectWindow == nil {
        projectWindow = delegate.open(url: URL(fileURLWithPath: base + "/projeto"))
    }
    let pw = projectWindow!
    let tree = pw.project!.tree
    let sb = pw.sidebar!
    guard waitUntil(30, { tree.isOpen && tree.root.children.contains { $0.displayName == "enx\(round)" } }) else {
        let st = tree.session.state(.root)
        print("DIAG header=\(tree.header) aberto=\(tree.isOpen) raiz=\(String(describing: st)) verificandoTudo=\(tree.session.isVerifyingAll) rodadas=\(tree.session.relistRounds) aplicados=\(tree.session.appliedResults) fsevents=\(tree.session.fseventsReceived) descartados=\(tree.session.eventsDiscarded) conferências=\(tree.session.rootChecksStarted) pendente=\(tree.session.isRootCheckPending) emVoo=\(tree.session.listingsInFlight) fila=\(tree.session.listingsQueued) ordenando=\(tree.sortsInFlight) filhos=\(tree.root.children.map(\.displayName)) núcleo=\((tree.session.entries(.root) ?? []).map(\.displayName))")
        check(false, "rodada \(round) B: pasta da enxurrada na árvore"); break
    }
    let folder = tree.root.children.first { $0.displayName == "enx\(round)" }!
    sb.outline.expandItem(folder)
    _ = waitUntil(5) { folder.listed }
    if editor == nil {
        let src = tree.root.children.first { $0.displayName == "src" }!
        sb.outline.expandItem(src)
        _ = waitUntil(5) { src.listed }
        editor = delegate.openFromProject(src.children.first { $0.displayName == "main.rs" }!, in: pw)
    }
    spin(0.5)
    nonisolated(unsafe) var created = 0.0
    DispatchQueue.global().async {
        let t = Date()
        for i in 0..<stormSize { touch(dir + "/arquivo-\(i).txt") }
        created = Date().timeIntervalSince(t)
    }
    let b = type(in: editor!)
    roundsB.append(b)
    let caught = waitUntil(30) { folder.children.count == stormSize }
    check(caught, "rodada \(round) B: árvore com os \(stormSize) arquivos depois da enxurrada")
    print(String(format: "rodada %d B (enxurrada):     tecla %@ · maior pausa %.1f ms · enxurrada criada em %.1f s, %d aplicações na árvore",
                 round, line(b.keyTotal), b.maxGap * 1000, created, tree.appliedUpdates))
    print(String(format: "    maior aplicação na árvore %.1f ms (ordenações inteiras %d, incrementais %d)", tree.maxApplyDuration * 1000, tree.fullSorts, tree.incrementalUpdates))
    fflush(stdout)
    sb.outline.collapseItem(folder)
    spin(0.3)
}

let allA = roundsA.flatMap(\.keyTotal), allB = roundsB.flatMap(\.keyTotal)
let lateA = zip(roundsA.flatMap(\.keyTotal), roundsA.flatMap(\.lateness)).map(+)
let lateB = zip(roundsB.flatMap(\.keyTotal), roundsB.flatMap(\.lateness)).map(+)
let gapA = roundsA.map(\.maxGap).max()!, gapB = roundsB.map(\.maxGap).max()!
print("\nRB3, \(stormSize) arquivos, \(roundsA.count) rodadas alternadas de \(keys) teclas")
print("  A sem projeto, tecla → desenho                 \(line(allA))")
print("  B enxurrada,   tecla → desenho                 \(line(allB))")
print("  A sem projeto, horário previsto → desenho      \(line(lateA))")
print("  B enxurrada,   horário previsto → desenho      \(line(lateB))")
print(String(format: "  maior pausa da thread principal: A %.1f ms, B %.1f ms", gapA * 1000, gapB * 1000))
print(String(format: "  p99 B − p99 A: tecla %+.2f ms; com atraso %+.2f ms", pct(allB, 0.99) - pct(allA, 0.99), pct(lateB, 0.99) - pct(lateA, 0.99)))
check(gapB < 0.1, String(format: "RB3: nenhuma pausa da thread principal acima de 100 ms durante a enxurrada (%.1f ms)", gapB * 1000))

for wc in delegate.controllers { wc.window?.close() }
spin(0.3)
exit(failures == 0 ? 0 : 1)
