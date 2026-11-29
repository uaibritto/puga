// Bloco 8, parte 2, E4 (ADR 0007, Q8, Q9, Q11): abertura rápida em janelas de verdade.
//
// 1. Menu e atalho: "Abrir rapidamente…" (⇧⌘O) no Arquivo, só numa janela de projeto.
// 2. Painel: abre em menos de 100 ms; seções "Abertos" (inclusive excluído aberto e
//    documento de fora do projeto, marcado) e "No projeto" (sem pastas, sem excluídos);
//    Return abre como aba do projeto (ou traz a existente); ⌘Return revela na barra
//    lateral; Esc fecha; VoiceOver.
// 3. Estados: parcial durante a construção (seleção preservada ao terminar), incompleto
//    com "Tentar de novo", leitura presa com "Aguardando o volume", indisponível na pasta
//    ampla (só os documentos abertos).
// 4. Tempos com 100 mil arquivos: abrir o painel; da tecla aos resultados na lista (p95).

import AppKit
import Darwin

ProjectDescriptorLimit.applyAtLaunch()
setvbuf(stdout, nil, _IOLBF, 0)
nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0
nonisolated(unsafe) var report: [String] = []
func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}
func measure(_ line: String) { report.append(line); print("     \(line)") }
@MainActor
func waitUntil(_ timeout: Double = 10, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    return cond()
}
@MainActor
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func touch(_ path: String) { close(open(path, O_CREAT | O_WRONLY, 0o644)) }
func hdiutil(_ args: [String]) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit(); return p.terminationStatus == 0
}
func pct(_ v: [Double], _ p: Double) -> Double {
    let s = v.sorted()
    return s.isEmpty ? 0 : s[min(s.count - 1, max(0, Int((p * Double(s.count)).rounded(.up)) - 1))] * 1000
}

let fm = FileManager.default
let tmp = NSTemporaryDirectory() + "orka-e4-\(getpid())"
try? fm.removeItem(atPath: tmp)
try! fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
let base = String(cString: realpath(tmp, nil)!)
defer { try? fm.removeItem(atPath: base) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
delegate.recoveryDirectory = URL(fileURLWithPath: base + "/Recovery")
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
delegate.presentAlert = { _ in }
delegate.noteRecent = { _ in }
delegate.projectObservation = ProjectObservationSettings(relistInterval: 0.05, rootCheckInterval: 0.3, rootCheckTimeout: 1.0)
for wc in delegate.controllers { wc.window?.close() }
spin(0.05)

@MainActor
func openProject(_ path: String) -> DocumentWindowController {
    let wc = delegate.open(url: URL(fileURLWithPath: path))!
    let tree = wc.project!.tree
    check(waitUntil { tree.isOpen && tree.root.listed }, "projeto aberto: \(path.split(separator: "/").last ?? "")")
    return wc
}
@MainActor
func indexState(_ wc: DocumentWindowController) -> IndexStateKind? { wc.project!.tree.session.indexStatusOffMain()?.presented }
@MainActor
func type(_ qo: QuickOpenController, _ text: String) {
    qo.field.stringValue = text
    qo.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: qo.field))
}
@MainActor
func settle(_ qo: QuickOpenController) {
    let n = qo.appliedQueries
    _ = waitUntil(3) { qo.appliedQueries > n }
    spin(0.02)
}
@MainActor
func items(_ qo: QuickOpenController) -> [QuickOpenItem] { qo.rows.compactMap { if case .item(let i) = $0 { i } else { nil } } }
@MainActor
func sections(_ qo: QuickOpenController) -> [String] { qo.rows.compactMap { if case .section(let s) = $0 { s } else { nil } } }
@MainActor
func command(_ qo: QuickOpenController, _ sel: Selector) {
    _ = qo.control(qo.field, textView: NSTextView(), doCommandBy: sel)
    spin(0.05)
}

// ═════ 1. Menu e atalho ═════
let r1 = base + "/projeto"
for d in ["src/domain", "docs", "target", ".git"] { try! fm.createDirectory(atPath: r1 + "/" + d, withIntermediateDirectories: true) }
for f in ["src/main.rs", "src/lib.rs", "src/domain/main_router.rs", "docs/manual.md", "target/main.o", ".git/HEAD", "README.md", "cafe\u{301}.txt"] { touch(r1 + "/" + f) }
try! "target/\n".write(toFile: r1 + "/.gitignore", atomically: false, encoding: .utf8)
try! "fora\n".write(toFile: base + "/externo-main.txt", atomically: false, encoding: .utf8)
let fileMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Arquivo" }?.submenu
let qoItem = fileMenu?.items.first { $0.title == "Abrir rapidamente…" }
check(qoItem?.keyEquivalent == "o" && qoItem?.keyEquivalentModifierMask == [.command, .shift], "menu Arquivo: \"Abrir rapidamente…\" com ⇧⌘O")
let loose = delegate.open(url: URL(fileURLWithPath: base + "/externo-main.txt"))!
check(loose.validateMenuItem(qoItem!) == false, "fora de uma janela de projeto: desabilitado")
let w = openProject(r1)
check(w.validateMenuItem(qoItem!), "na janela de projeto: habilitado")
check(waitUntil(5) { indexState(w) == .available }, "índice disponível")

// ═════ 2. Painel ═════
// Um arquivo excluído aberto explicitamente: aparece entre os abertos.
let tree = w.project!.tree
let targetNode = tree.root.children.first { $0.displayName == "target" }!
w.sidebar!.outline.expandItem(targetNode)
_ = waitUntil(3) { targetNode.listed }
let excludedTab = delegate.openFromProject(targetNode.children.first { $0.displayName == "main.o" }!, in: w)!
spin(0.1)
let t0 = ProcessInfo.processInfo.systemUptime
w.window?.makeKeyAndOrderFront(nil)
w.showQuickOpen(nil)
let qo = w.quickOpen!
let opened = waitUntil(1) { qo.isVisible && qo.panel.firstResponder === qo.field.currentEditor() }
measure(String(format: "painel aberto em %.1f ms (critério 6: < 100 ms)", (ProcessInfo.processInfo.systemUptime - t0) * 1000))
check(opened && (ProcessInfo.processInfo.systemUptime - t0) < 0.1, "painel aberto, com o foco no campo, em menos de 100 ms")
check(qo.field.accessibilityLabel() == "Abrir rapidamente: nome do arquivo", "VoiceOver: campo com rótulo")
type(qo, "main")
settle(qo)
let r = items(qo)
check(sections(qo) == ["Abertos", "No projeto"], "seções: abertos primeiro, depois o projeto (\(sections(qo)))")
let openSec = r.filter { if case .open = $0.source { true } else { false } }
let idxSec = r.filter { $0.source == .index }
check(openSec.contains { $0.detail == "target/main.o" }, "arquivo excluído aberto aparece entre os abertos")
check(openSec.contains { $0.source == .open(external: true) && $0.name == "externo-main.txt" }, "documento de fora do projeto, marcado como externo")
check(idxSec.map(\.detail) == ["src/main.rs", "src/domain/main_router.rs"], "do índice: só arquivos, sem excluídos nem .git, na ordem do núcleo (\(idxSec.map(\.detail)))")
let cell = qo.tableView(qo.table, viewFor: nil, row: qo.rows.firstIndex { if case .item(let i) = $0 { i.detail == "src/main.rs" } else { false } }!) as? QuickOpenCell
check(cell?.accessibilityLabel() == "main.rs, src/main.rs", "VoiceOver: linha lida como \"nome, caminho\"")
let extCell = qo.tableView(qo.table, viewFor: nil, row: qo.rows.firstIndex { if case .item(let i) = $0 { i.source == .open(external: true) } else { false } }!) as? QuickOpenCell
check(extCell?.pathLabel.stringValue.hasPrefix("Fora do projeto") == true, "externo marcado na linha")
// NFC na consulta, NFD no disco.
type(qo, "caf\u{e9}")
settle(qo)
check(items(qo).contains { $0.detail == "cafe\u{301}.txt" }, "consulta em NFC encontra o nome em NFD (bytes do disco)")
// Teclado: setas pulam os títulos; Return abre como aba do projeto.
type(qo, "rs")
settle(qo)
let firstSel = qo.selectedItem
command(qo, #selector(NSResponder.moveDown(_:)))
check(qo.selectedItem != firstSel && qo.selectedItem != nil, "seta para baixo: próximo resultado")
type(qo, "lib")
settle(qo)
check(qo.selectedItem?.detail == "src/lib.rs", "primeiro resultado selecionado")
let before = delegate.controllers.filter { $0.project === w.project }.count
command(qo, #selector(NSResponder.insertNewline(_:)))
check(waitUntil(2) { delegate.controllers.contains { $0.filePath?.hasSuffix("/src/lib.rs") == true } }, "Return: abre o arquivo")
let libTab = delegate.controllers.first { $0.filePath?.hasSuffix("/src/lib.rs") == true }!
check(libTab.project === w.project && delegate.controllers.filter { $0.project === w.project }.count == before + 1, "como aba do projeto")
check(!qo.isVisible, "o painel fecha ao abrir")
// De novo: traz a aba existente.
w.window?.makeKeyAndOrderFront(nil)
w.showQuickOpen(nil)
type(qo, "lib")
settle(qo)
check(qo.selectedItem?.source == .open(external: false) && sections(qo) == ["Abertos"], "arquivo já aberto aparece uma vez, entre os abertos")
command(qo, #selector(NSResponder.insertNewline(_:)))
check(delegate.controllers.filter { $0.filePath?.hasSuffix("/src/lib.rs") == true }.count == 1, "já aberto: traz a aba, sem duplicar")
// ⌘Return: revela na barra lateral.
w.window?.makeKeyAndOrderFront(nil)
w.showQuickOpen(nil)
type(qo, "mainrou")
settle(qo)
qo.revealSelected()
check(waitUntil(3) { w.sidebar!.selectedNodes.first?.displayName == "main_router.rs" }, "⌘Return: revelado e selecionado na barra lateral")
// Esc fecha.
w.showQuickOpen(nil)
command(qo, #selector(NSResponder.cancelOperation(_:)))
check(!qo.isVisible, "Esc fecha")
excludedTab.window?.close()
libTab.window?.close()
loose.window?.close()
spin(0.2)

// ═════ 3. Estados ═════
final class Hold: @unchecked Sendable {
    let lock = NSLock()
    var holding = false
    var delay = 0.0
    let gate = DispatchSemaphore(value: 0)
    func hook() {
        let (h, d) = lock.withLock { (holding, delay) }
        if d > 0 { Thread.sleep(forTimeInterval: d) }
        if h { gate.wait() }
    }
}
// Parcial durante a construção; a seleção é preservada quando termina.
let r3 = base + "/estados"
for d in 0..<30 {
    try! fm.createDirectory(atPath: r3 + "/p\(d)", withIntermediateDirectories: true)
    touch(r3 + "/p\(d)/alvo\(d).rs")
}
let w3 = delegate.open(url: URL(fileURLWithPath: r3))!
let s3 = w3.project!.tree.session
let hold = Hold()
hold.lock.withLock { hold.delay = 0.08 }
s3.setIndexListingHookForTests { hold.hook() }
_ = waitUntil(5) { w3.project!.tree.isOpen }
w3.window?.makeKeyAndOrderFront(nil)
w3.showQuickOpen(nil)
let q3 = w3.quickOpen!
type(q3, "alvo")
check(waitUntil(5) { q3.presented == .building && q3.statusLabel.stringValue.hasPrefix("Parcial, indexando…") && !items(q3).isEmpty },
      "construindo: resultados marcados como parciais (\(q3.statusLabel.stringValue))")
command(q3, #selector(NSResponder.moveDown(_:)))
let chosen = q3.selectedItem
check(waitUntil(10) { q3.presented == .available && q3.statusLabel.stringValue.isEmpty }, "terminou: disponível, sem a marca de parcial")
spin(0.3)
check(q3.selectedItem == chosen && items(q3).count == 30, "seleção preservada quando o índice termina (\(chosen?.detail ?? "nil"))")
check(q3.announcements.contains { $0.hasPrefix("Parcial") } && q3.announcements.last == "Índice disponível", "VoiceOver: mudanças de estado anunciadas (\(q3.announcements.suffix(2)))")
hold.lock.withLock { hold.delay = 0 }
// Incompleto: pasta ilegível; "Tentar de novo".
try! fm.createDirectory(atPath: r3 + "/trancada", withIntermediateDirectories: true)
touch(r3 + "/trancada/alvo-x.rs")
chmod(r3 + "/trancada", 0)
check(waitUntil(5) { q3.presented == .incomplete && q3.statusLabel.stringValue.hasPrefix("Índice incompleto") && q3.actionButton.title == "Tentar de novo" && q3.actionButton.isEnabled },
      "incompleto: motivo e \"Tentar de novo\" (\(q3.statusLabel.stringValue))")
chmod(r3 + "/trancada", 0o755)
q3.actionButton.performClick(nil)
check(waitUntil(5) { q3.presented == .available }, "\"Tentar de novo\": disponível")
type(q3, "alvo-x")
settle(q3)
check(items(q3).first?.detail == "trancada/alvo-x.rs", "o que faltava aparece")
// Leitura presa (retida além de 5 s): "Aguardando o volume", desabilitado.
hold.lock.withLock { hold.holding = true }
touch(r3 + "/p1/novo.rs")
check(waitUntil(8) { q3.statusLabel.stringValue.hasPrefix("O volume não responde") && q3.actionButton.title == "Aguardando o volume" && !q3.actionButton.isEnabled },
      "leitura presa: \"O volume não responde\" e \"Aguardando o volume\" desabilitado")
hold.lock.withLock { hold.holding = false }
hold.gate.signal()
check(waitUntil(5) { q3.presented == .available }, "retomada: disponível")
s3.setIndexListingHookForTests(nil)
q3.close()
w3.window?.close()
spin(0.2)
// Indisponível: pasta ampla; só os documentos abertos.
let dmg = base + "/ampla.dmg", mnt = base + "/mnt"
try? fm.createDirectory(atPath: mnt, withIntermediateDirectories: true)
if hdiutil(["create", "-quiet", "-size", "8m", "-fs", "APFS", "-volname", "ORKAE4", dmg]) && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) {
    touch(mnt + "/alvo.rs")
    let wa = openProject(mnt)
    let alvo = wa.project!.tree.root.children.first { $0.displayName == "alvo.rs" }!
    _ = delegate.openFromProject(alvo, in: wa)
    wa.window?.makeKeyAndOrderFront(nil)
    wa.showQuickOpen(nil)
    let qa = wa.quickOpen!
    type(qa, "alvo")
    check(waitUntil(3) { qa.presented == .unavailable && qa.statusLabel.stringValue.hasPrefix("Índice indisponível em pasta ampla") }, "pasta ampla: índice indisponível, com o motivo")
    settle(qa)
    check(sections(qa) == ["Abertos"] && items(qa).count == 1, "pasta ampla: só os documentos abertos")
    qa.close()
    for wc in delegate.controllers where wc.project === wa.project { wc.window?.close() }
    spin(0.3)
    _ = hdiutil(["detach", "-quiet", "-force", mnt])
} else {
    check(false, "imagem para a pasta ampla")
}

// ═════ 4. Tempos com 100 mil arquivos ═════
let r4 = base + "/grande"
for d in 0..<1000 {
    let dir = r4 + "/modulo_\(d / 100)/pasta_\(d)"
    try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for f in 0..<100 { touch(dir + "/ArquivoFonte_\(d)_\(f).rs") }
}
spin(1.0)
let w4 = openProject(r4)
check(waitUntil(60) { indexState(w4) == .available }, "100 mil: índice disponível")
w4.window?.makeKeyAndOrderFront(nil)
let t4 = ProcessInfo.processInfo.systemUptime
w4.showQuickOpen(nil)
let q4 = w4.quickOpen!
_ = waitUntil(1) { q4.isVisible }
let openTime = ProcessInfo.processInfo.systemUptime - t4
check(openTime < 0.1, String(format: "100 mil: painel aberto em %.1f ms (< 100 ms)", openTime * 1000))
var keys: [String] = []
for word in ["arquivo", "modulo9", "pasta_99", "af_5_7", "zz", "arqfonte_999_99"] {
    for i in 1...word.count { keys.append(String(word.prefix(i))) }
}
q4.resetTimingForTests()
for k in keys {
    type(q4, k)
    settle(q4)
}
let d = q4.queryDurations
for (k, t) in zip(keys, d) where t > 0.025 { print(String(format: "     lenta: \"%@\" %.1f ms", k, t * 1000)) }
check(!d.isEmpty && pct(d, 0.95) < 50, String(format: "100 mil: da tecla aos resultados na lista, p95 %.1f ms (< 50 ms)", pct(d, 0.95)))
measure(String(format: "100 mil arquivos: painel %.1f ms; %d teclas, da tecla aos resultados: p50 %.1f · p95 %.1f · máx %.1f ms",
               openTime * 1000, d.count, pct(d, 0.5), pct(d, 0.95), (d.max() ?? 0) * 1000))
type(q4, "arquivofonte_999_99")
settle(q4)
check(items(q4).first?.name == "ArquivoFonte_999_99.rs", "o mais parecido primeiro (\(items(q4).first?.name ?? "nil"))")
type(q4, "a")
settle(q4)
check(items(q4).count == ProjectQuickOpenLimits.maxResults && q4.countLabel.stringValue.hasPrefix("Mostrando 100 de"), "limite de 100 resultados, com o total (\(q4.countLabel.stringValue))")
q4.close()
w4.window?.close()
spin(0.5)

print("\n\(passes) ok, \(failures) falhas")
for line in report { print("MEDIDA \(line)") }
exit(failures == 0 ? 0 : 1)
