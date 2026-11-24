// Bloco 4, D2: proteção do trabalho, em janelas de verdade.
// Cópia de recuperação (pasta privada, 2 s e 30 s, segundo plano, com e sem título,
// apagada ao salvar ou descartar), encerramento forçado real (kill -9 de um processo
// filho) e recuperação byte a byte, falha durante a recuperação, gravações
// interrompidas e cópias danificadas, falhas de gravação, permissões, e alteração
// externa com e sem edições locais.
//
// Modos de processo filho (usados pelo próprio teste):
//   --filho-digita <pasta> <arquivo>  abre o arquivo e um documento novo, digita, grava
//                                     as cópias e espera ser encerrado à força;
//   --filho-restaura <pasta>          restaura as cópias e espera ser encerrado à força.

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

@MainActor
func pump(_ seconds: Double = 0.03) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

/// Espera `cond` (rodando o run loop) até `timeout`; devolve o tempo gasto, ou nil.
@MainActor
func wait(_ timeout: Double, _ cond: () -> Bool) -> Double? {
    let start = CACurrentMediaTime()
    while CACurrentMediaTime() - start < timeout {
        if cond() { return CACurrentMediaTime() - start }
        pump(0.01)
    }
    return cond() ? CACurrentMediaTime() - start : nil
}

@MainActor
func type(_ wc: DocumentWindowController, _ text: String) {
    wc.window?.makeFirstResponder(wc.textView.viewport)
    wc.textView.viewport.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
}

@MainActor
func contents(_ wc: DocumentWindowController) -> Data { wc.textView.viewport.document?.contents ?? Data() }

let fm = FileManager.default
func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
func mode(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) ?? -1 }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let args = CommandLine.arguments

// Textos com acentos, CJK, emoji e CRLF (recuperação byte a byte).
let typedUntitled = "rascunho ç 日本語 🙂\r\nsegunda linha"
let typedFile = "inserido 🧪 "
let originalFile = "linha original\r\nsem quebra final"

// ───────────── processos filhos ─────────────

if args.count >= 4, args[1] == "--filho-digita" {
    let d = AppDelegate()
    app.delegate = d
    d.recoveryDirectory = URL(fileURLWithPath: args[2])
    d.recoveryDelays = (0.2, 30)
    d.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let w1 = d.newDocument()
    type(w1, typedUntitled)
    let w2 = d.open(url: URL(fileURLWithPath: args[3]))!
    type(w2, typedFile)
    _ = wait(5) { w1.recovery?.completedWrites.isEmpty == false && w2.recovery?.completedWrites.isEmpty == false }
    print("PRONTO")
    fflush(stdout)
    while true { pump(1) } // até o kill -9
}

if args.count >= 3, args[1] == "--filho-restaura" {
    let d = AppDelegate()
    app.delegate = d
    d.recoveryDirectory = URL(fileURLWithPath: args[2])
    d.presentAlert = { _ in }
    d.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    print("RESTAURADO \(d.controllers.count)")
    fflush(stdout)
    while true { pump(1) }
}

// ───────────── processo principal ─────────────

let root = fm.temporaryDirectory.appendingPathComponent("orka-d2-\(ProcessInfo.processInfo.processIdentifier)")
try? fm.removeItem(at: root)
try! fm.createDirectory(at: root, withIntermediateDirectories: true)
let rootReal = URL(fileURLWithPath: realpath(root.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? root.path)

@MainActor
func write(_ name: String, _ text: String) -> URL {
    let url = rootReal.appendingPathComponent(name)
    try! Data(text.utf8).write(to: url)
    return url
}

let delegate = AppDelegate()
app.delegate = delegate
let mainDir = rootReal.appendingPathComponent("Recovery")
delegate.recoveryDirectory = mainDir
nonisolated(unsafe) var alerts: [String] = []
delegate.presentAlert = { alerts.append($0.messageText) }
delegate.recentURLs = { [] }
delegate.noteRecent = { _ in }
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

/// Responde à folha (alerta) da janela com o botão `n` (1 = primeiro).
@MainActor
func answer(_ wc: DocumentWindowController, _ n: Int) -> Bool {
    guard let w = wc.window, let sheet = w.attachedSheet else { return false }
    w.endSheet(sheet, returnCode: NSApplication.ModalResponse(rawValue: 999 + n))
    pump()
    return true
}

@MainActor
func closeAll() {
    for wc in delegate.controllers { wc.window?.close() }
    pump()
    delegate.recoveryStore?.queue.sync {}
}

// ───── 1. Pasta privada ─────
let isBackupExcluded = (try? mainDir.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
check(delegate.ownsRecovery && mode(mainDir) == 0o700 && isBackupExcluded, "pasta de recuperação criada com 0700, fora do backup do Time Machine, com o bloqueio desta instância")
let defaultPath = RecoveryStore.defaultDirectory.path
check(defaultPath.hasSuffix("/Library/Application Support/dev.orka.Orka/Recovery.noindex") && !defaultPath.contains("Mobile Documents") && !defaultPath.contains("CloudStorage"),
      "pasta padrão em Application Support (local, sem sincronização), fora do Spotlight (.noindex)")

// ───── 2. Documento sem título: cópia 2 s depois da última alteração ─────
let u = delegate.newDocument()
type(u, typedUntitled)
let t0 = CACurrentMediaTime()
let uFile = u.recovery!.fileURL
_ = wait(1.5) { exists(uFile) }
check(!exists(uFile), "nenhuma cópia antes de 2 s sem digitação")
let firstWrite = wait(3) { exists(uFile) }.map { _ in CACurrentMediaTime() - t0 }
check((firstWrite ?? 0) >= 1.95 && (firstWrite ?? 99) <= 2.6, String(format: "cópia gravada %.2f s depois da última tecla (2 s)", firstWrite ?? -1))
let ru = try? RecoveryFiles.read(uFile)
check(ru?.document.contents == Data(typedUntitled.utf8) && ru?.isUntitled == true && ru?.label == "Sem título" && mode(uFile) == 0o600,
      "sem título: cópia byte a byte (acentos, CJK, emoji, CRLF), com o nome da janela, permissão 0600")

// ───── 3. Digitação contínua: pelo menos a cada 30 s ─────
let cont = delegate.newDocument()
let cFile = cont.recovery!.fileURL
let c0 = CACurrentMediaTime()
var typed = ""
var appearedAt: Double?
while CACurrentMediaTime() - c0 < 33 {
    type(cont, "x"); typed += "x"
    if appearedAt == nil, exists(cFile) { appearedAt = CACurrentMediaTime() - c0 }
    pump(0.5) // nunca 2 s sem digitar
}
check(appearedAt.map { $0 >= 29.5 && $0 <= 31.5 } == true, String(format: "digitação contínua (uma tecla a cada 0,5 s): primeira cópia aos %.1f s (30 s)", appearedAt ?? -1))
_ = wait(3) { (try? RecoveryFiles.read(cFile))?.document.contents == Data(typed.utf8) }
check((try? RecoveryFiles.read(cFile))?.document.contents == Data(typed.utf8), "parou de digitar: a cópia seguinte tem todo o texto")
closeAll()

// ───── 4. Segundo plano: a cópia de um documento grande não segura a thread principal ─────
let bigLine = String(repeating: "0123456789 ação 日本 🙂 ", count: 4) + "\n"
let big = write("grande.txt", String(repeating: bigLine, count: (20 << 20) / bigLine.utf8.count))
let wb = delegate.open(url: big)!
type(wb, "a")
var flushCost = 0.0, maxKey = 0.0
let f0 = CACurrentMediaTime()
wb.recovery!.flush()
flushCost = CACurrentMediaTime() - f0
for _ in 0..<20 {
    let k0 = CACurrentMediaTime()
    type(wb, "b")
    maxKey = max(maxKey, CACurrentMediaTime() - k0)
}
let bigDone = wait(20) { wb.recovery?.completedWrites.isEmpty == false }
check(flushCost < 0.005 && bigDone != nil, String(format: "20 MiB: iniciar a cópia custa %.2f ms na thread principal; gravada em segundo plano", flushCost * 1000))
check(maxKey < 0.05, String(format: "20 teclas durante a gravação da cópia: máx. %.1f ms por tecla", maxKey * 1000))
closeAll()
try? fm.removeItem(at: big)

// ───── 5. Com arquivo: nunca grava no original; salvar e descartar apagam a cópia ─────
let fa = write("a.txt", originalFile)
let faBefore = try! Data(contentsOf: fa)
let faDate = try! fm.attributesOfItem(atPath: fa.path)[.modificationDate] as! Date
let wa = delegate.open(url: fa)!
type(wa, typedFile)
wa.recovery!.flush()
_ = wait(3) { exists(wa.recovery!.fileURL) }
let ra = try? RecoveryFiles.read(wa.recovery!.fileURL)
check(ra?.path == fa.path && ra?.document.contents == contents(wa) && ra?.isUntitled == false, "com arquivo: cópia com o caminho do documento e o texto não salvo")
check((try? Data(contentsOf: fa)) == faBefore && (try? fm.attributesOfItem(atPath: fa.path)[.modificationDate] as? Date) == faDate,
      "a cópia nunca toca no arquivo original (bytes e data intactos)")
check(!wa.recovery!.fileURL.path.hasPrefix(rootReal.appendingPathComponent("a.txt").path) && wa.recovery!.fileURL.deletingLastPathComponent().path == mainDir.path,
      "a cópia fica só na pasta privada")
wa.save(completion: nil)
pump()
delegate.recoveryStore?.queue.sync {}
pump()
check(!exists(wa.recovery!.fileURL) && wa.window?.attachedSheet == nil, "salvar apaga a cópia de recuperação")
type(wa, "z")
wa.recovery!.flush()
_ = wait(3) { exists(wa.recovery!.fileURL) }
wa.textView.viewport.undo(nil)
pump()
delegate.recoveryStore?.queue.sync {}
pump()
check(!(wa.textView.viewport.document?.isModified ?? true) && !exists(wa.recovery!.fileURL), "desfazer até o estado salvo apaga a cópia")
type(wa, "y")
wa.recovery!.flush()
_ = wait(3) { exists(wa.recovery!.fileURL) }
let waFile = wa.recovery!.fileURL
wa.window?.performClose(nil)
pump()
check(answer(wa, 2), "fechar com alterações pergunta (Salvar, Não salvar, Cancelar)")
delegate.recoveryStore?.queue.sync {}
pump()
check(!exists(waFile) && wa.window?.isVisible == false, "\"Não salvar\" fecha e apaga a cópia")
closeAll()

// ───── 6. Falha ao gravar a cópia: aviso, sem perder nada; permissões corrigidas ─────
let wf = delegate.newDocument()
type(wf, "texto")
try! fm.createDirectory(at: wf.recovery!.fileURL, withIntermediateDirectories: false) // o destino vira uma pasta
wf.recovery!.flush()
_ = wait(3) { wf.recovery?.lastError != nil }
let statusText = (wf.window?.contentView?.subviews.compactMap { $0 as? NSStackView }.flatMap { $0.arrangedSubviews }.compactMap { ($0 as? NSTextField)?.stringValue } ?? []).joined(separator: " ")
check(wf.recovery?.lastError != nil && statusText.contains("cópia de recuperação não foi gravada") && contents(wf) == Data("texto".utf8),
      "gravação recusada (destino não é arquivo): aviso na barra de estado, texto intacto")
try! fm.removeItem(at: wf.recovery!.fileURL)
try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mainDir.path)
wf.recovery!.flush()
_ = wait(3) { wf.recovery?.lastError == nil && exists(wf.recovery!.fileURL) }
check(wf.recovery?.lastError == nil && exists(wf.recovery!.fileURL) && mode(mainDir) == 0o700, "próxima gravação funciona; pasta aberta demais volta a 0700")
let linkDir = rootReal.appendingPathComponent("link-recovery")
try! fm.createSymbolicLink(at: linkDir, withDestinationURL: rootReal)
let linkStore = RecoveryStore(directory: linkDir)
check(!linkStore.prepare() && linkStore.unavailableReason?.contains("link simbólico") == true, "pasta de recuperação que é link simbólico: recusada")
closeAll()

// ───── 7. Encerramento forçado (kill -9) e recuperação byte a byte ─────
final class Child: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var out = ""
    init(_ arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.lock.withLock { self?.out += s }
        }
        try! process.run()
    }
    var output: String { lock.withLock { out } }
    func kill9() {
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }
}

let crashDir = rootReal.appendingPathComponent("Crash")
let crashFile = write("doc.txt", originalFile)
let crashBefore = try! Data(contentsOf: crashFile)
let child = Child(["--filho-digita", crashDir.path, crashFile.path])
let ready = wait(20) { child.output.contains("PRONTO") }
check(ready != nil, "processo filho digitou em 2 documentos e gravou as cópias")
let otherInstance = RecoveryStore(directory: crashDir)
check(!otherInstance.prepare(), "com o filho vivo, outra instância não pega as cópias dele (bloqueio)")
otherInstance.relinquish()
child.kill9()
check(child.process.terminationReason == .uncaughtSignal && child.process.terminationStatus == SIGKILL, "filho encerrado à força (SIGKILL)")
let leftovers = ((try? fm.contentsOfDirectory(atPath: crashDir.path)) ?? []).filter { $0.hasSuffix(".orkarec") }
check(leftovers.count == 2, "ficaram 2 cópias depois do encerramento forçado")

@MainActor
func restoreFrom(_ dir: URL) -> [DocumentWindowController] {
    delegate.recoveryStore?.relinquish()
    delegate.recoveryDirectory = dir
    delegate.startRecovery()
    return delegate.restoreRecoveredDocuments()
}

var restored = restoreFrom(crashDir)
pump()
var rUntitled = restored.first { $0.filePath == nil }
var rFile = restored.first { $0.filePath != nil }
let expectedFile = Data((typedFile + originalFile).utf8)
check(restored.count == 2 && rUntitled.map(contents) == Data(typedUntitled.utf8) && rFile.map(contents) == expectedFile,
      "ao reabrir: os 2 documentos restaurados byte a byte")
check(rUntitled?.window?.title == "Sem título" && rFile?.filePath == crashFile.path && (try? Data(contentsOf: crashFile)) == crashBefore,
      "restaurados com o nome e o arquivo certos; o original não foi tocado")
check(restored.allSatisfy { $0.hasUnsavedChanges && $0.window?.isDocumentEdited == true && $0.notice == .recovered(originalChanged: false) && $0.noticeBar.buttonTitles == ["Manter", "Descartar"] },
      "restaurados como não salvos, cada um na própria janela, com a faixa \"Recuperado após falha\" (Manter, Descartar)")
check(restored.allSatisfy { exists($0.recovery!.fileURL) }, "as cópias continuam até salvar ou descartar")

// ───── 8. Encerramento forçado durante a recuperação ─────
for wc in restored { wc.window?.close() } // sem salvar nem descartar: a cópia fica
pump()
delegate.recoveryStore?.queue.sync {}
delegate.recoveryStore?.relinquish()
let child2 = Child(["--filho-restaura", crashDir.path])
check(wait(20) { child2.output.contains("RESTAURADO 2") } != nil, "filho restaurou os 2 documentos")
child2.kill9()
restored = restoreFrom(crashDir)
pump()
rUntitled = restored.first { $0.filePath == nil }
rFile = restored.first { $0.filePath != nil }
check(restored.count == 2 && rUntitled.map(contents) == Data(typedUntitled.utf8) && rFile.map(contents) == expectedFile,
      "encerrado à força durante a recuperação: na próxima, os mesmos bytes")

// ───── 9. Faixa "Recuperado após falha": Manter e Descartar ─────
let untitledCopy = rUntitled!.recovery!.fileURL
rUntitled!.noticeBar.press("Descartar")
pump()
check(rUntitled!.lastAlert?.messageText == "Descartar o texto recuperado?", "Descartar pede confirmação")
_ = answer(rUntitled!, 1)
delegate.recoveryStore?.queue.sync {}
pump()
check(rUntitled!.window?.isVisible == false && !exists(untitledCopy), "Descartar (sem título): janela fechada e cópia apagada")
let fileCopy = rFile!.recovery!.fileURL
rFile!.noticeBar.press("Manter")
pump()
check(rFile!.notice == nil && rFile!.hasUnsavedChanges && exists(fileCopy), "Manter: faixa some, texto continua não salvo, cópia mantida")
rFile!.save(completion: nil)
pump()
delegate.recoveryStore?.queue.sync {}
check((try? Data(contentsOf: crashFile)) == expectedFile && !exists(fileCopy), "salvar o recuperado grava o arquivo e apaga a cópia")
closeAll()

// Descartar um documento com arquivo: a janela volta à versão do disco.
let disc = write("descartar.txt", "do disco\n")
let wdisc = delegate.open(url: disc)!
type(wdisc, "não salvo ")
wdisc.recovery!.flush()
_ = wait(3) { exists(wdisc.recovery!.fileURL) }
wdisc.window?.close()
pump()
let dd = restoreFrom(delegate.recoveryDirectory)
pump()
dd.first?.noticeBar.press("Descartar")
pump()
_ = dd.first.map { answer($0, 1) }
delegate.recoveryStore?.queue.sync {}
pump()
check(dd.count == 1 && dd.first.map(contents) == Data("do disco\n".utf8) && dd.first?.hasUnsavedChanges == false && dd.first?.window?.isVisible == true,
      "Descartar (com arquivo): a janela volta a mostrar o arquivo como está no disco")
closeAll()

// O arquivo mudou depois da cópia: salvar não sobrescreve.
let moved = write("mudou.txt", "antes\n")
let wm = delegate.open(url: moved)!
type(wm, "meu ")
wm.recovery!.flush()
_ = wait(3) { exists(wm.recovery!.fileURL) }
wm.window?.close()
pump()
try! Data("alterado por outro programa\n".utf8).write(to: moved)
let mm = restoreFrom(delegate.recoveryDirectory)
pump()
check(mm.first?.notice == .recovered(originalChanged: true) && mm.first?.noticeBar.message.contains("salvar vai pedir outro arquivo") == true,
      "arquivo mudou depois da cópia: a faixa avisa")
mm.first?.save(completion: nil)
pump()
check((try? String(contentsOf: moved, encoding: .utf8)) == "alterado por outro programa\n" && mm.first?.lastAlert?.messageText == "O arquivo foi alterado fora do Orka.",
      "salvar o recuperado não sobrescreve o arquivo alterado: oferece Salvar como")
_ = mm.first.map { answer($0, 2) }
closeAll()

// ───── 10. Gravação interrompida e cópias danificadas ─────
let badDir = rootReal.appendingPathComponent("Danos")
try! RecoveryFiles.prepare(badDir)
let good = EditorDocument.newUntitled()
good.replaceSelection(with: "cópia boa")
try! good.recoverySnapshot().write(directory: badDir, id: "boa", label: "Sem título 4")
let other = EditorDocument.newUntitled()
other.replaceSelection(with: String(repeating: "texto longo ", count: 100))
try! other.recoverySnapshot().write(directory: badDir, id: "cortada", label: "")
let full = try! Data(contentsOf: badDir.appendingPathComponent("cortada.orkarec"))
try! full.prefix(full.count / 2).write(to: badDir.appendingPathComponent("cortada.orkarec")) // gravação interrompida no meio
try! Data("não é uma cópia".utf8).write(to: badDir.appendingPathComponent("lixo.orkarec"))
try! Data("meio arquivo".utf8).write(to: badDir.appendingPathComponent(".boa.123-456-7.tmp")) // temporário de gravação interrompida
alerts.removeAll()
let bad = restoreFrom(badDir)
pump()
let damagedNames = Set((try? fm.contentsOfDirectory(atPath: badDir.appendingPathComponent("Danificadas").path)) ?? [])
check(bad.count == 1 && bad.first.map(contents) == Data("cópia boa".utf8) && bad.first?.window?.title == "Sem título 4", "só a cópia íntegra é restaurada")
check(damagedNames == ["cortada.orkarec", "lixo.orkarec"] && mode(badDir.appendingPathComponent("Danificadas")) == 0o700 && alerts.contains { $0.contains("2 cópias de recuperação estavam danificadas") },
      "cópias danificadas ou incompletas não são abertas: guardadas em \"Danificadas\" (0700), com aviso")
check(!exists(badDir.appendingPathComponent(".boa.123-456-7.tmp")) && exists(badDir.appendingPathComponent("boa.orkarec")), "temporário de gravação interrompida removido; a cópia válida fica")
closeAll()
_ = restoreFrom(mainDir)
closeAll()

// ───── 11. Alteração externa sem edições locais: recarrega em até 1 s ─────
let ext = write("externo.txt", "linha um\nlinha dois\nlinha três\n")
let we = delegate.open(url: ext)!
pump(0.2)
let line1Start = we.textView.viewport.document!.lineStartByte(1)
we.textView.viewport.document!.setSelection(.caret(line1Start + 6))
let e0 = CACurrentMediaTime()
try! Data("linha um\nLINHA dois alterada\nlinha três\n".utf8).write(to: ext) // gravação no lugar
let reload1 = wait(1.5) { we.reloadCount == 1 }.map { _ in CACurrentMediaTime() - e0 }
let doc1 = we.textView.viewport.document!
check((reload1 ?? 9) <= 1.0 && contents(we) == (try? Data(contentsOf: ext)) && !we.hasUnsavedChanges,
      String(format: "alterado fora (no lugar), sem edições: recarregado em %.0f ms (até 1 s), bytes iguais aos do disco", (reload1 ?? -1) * 1000))
check(doc1.selection.head == doc1.lineStartByte(1) + 6, "cursor mantido na mesma linha e coluna")
let tmpExt = write("externo.tmp", "nova versão\nsó duas linhas")
let e1 = CACurrentMediaTime()
_ = rename(tmpExt.path, ext.path) // troca atômica, como outros editores salvam
let reload2 = wait(1.5) { we.reloadCount == 2 }.map { _ in CACurrentMediaTime() - e1 }
let doc2 = we.textView.viewport.document!
check((reload2 ?? 9) <= 1.0 && contents(we) == Data("nova versão\nsó duas linhas".utf8),
      String(format: "troca atômica por outro programa: recarregado em %.0f ms", (reload2 ?? -1) * 1000))
check(doc2.line(ofByte: doc2.selection.head) == 1 && doc2.selection.head == doc2.lineStartByte(1) + 6, "cursor na posição mais próxima no texto novo")
type(we, "!")
we.save(completion: nil)
pump(0.6)
check(we.reloadCount == 2 && we.notice == nil && !we.hasUnsavedChanges, "o salvamento do próprio Orka não é tratado como alteração externa")

// ───── 12. Alteração externa com edições locais: avisa; nada é descartado ─────
type(we, "meu texto ")
let mine = contents(we)
try! Data("versão de fora\n".utf8).write(to: ext)
let noticeTime = wait(1.5) { if case .externallyModified = we.notice { return true }; return false }
check(noticeTime != nil && contents(we) == mine && we.noticeBar.buttonTitles == ["Recarregar", "Manter minha versão"] && (try? String(contentsOf: ext, encoding: .utf8)) == "versão de fora\n",
      "com edições locais: faixa com \"Recarregar\" e \"Manter minha versão\"; texto e disco intactos")
we.noticeBar.press("Manter minha versão")
pump()
check(we.notice == nil && we.hasUnsavedChanges && contents(we) == mine, "Manter minha versão: o texto do editor fica, não salvo")
we.save(completion: nil)
pump()
check((try? Data(contentsOf: ext)) == mine && we.window?.attachedSheet == nil, "depois de Manter minha versão, salvar grava por escolha explícita")
type(we, "de novo ")
try! Data("outra de fora\n".utf8).write(to: ext)
_ = wait(1.5) { if case .externallyModified = we.notice { return true }; return false }
let weCopy = we.recovery!.fileURL
we.recovery!.flush()
_ = wait(3) { exists(weCopy) }
we.noticeBar.press("Recarregar")
pump()
check(we.lastAlert?.messageText.hasPrefix("Recarregar") == true && we.hasUnsavedChanges, "Recarregar pede confirmação antes de descartar as alterações")
_ = answer(we, 1)
delegate.recoveryStore?.queue.sync {}
pump()
check(contents(we) == Data("outra de fora\n".utf8) && !we.hasUnsavedChanges && we.notice == nil && !exists(weCopy), "Recarregar confirmado: versão do disco, sem alterações, cópia apagada")

// ───── 13. Arquivo apagado fora do Orka ─────
type(we, "x")
try! fm.removeItem(at: ext)
let missingTime = wait(1.5) { we.notice == .missing }
check(missingTime != nil && String(decoding: contents(we), as: UTF8.self).contains("x") && we.noticeBar.buttonTitles == ["Salvar como…", "Ignorar"], "arquivo apagado: faixa avisa, texto continua aberto")
closeAll()

// ───── 14. Saída normal: nenhuma cópia fica ─────
let exitDir = rootReal.appendingPathComponent("Saida")
_ = restoreFrom(exitDir)
let q1 = delegate.newDocument()
type(q1, "a")
q1.recovery!.flush()
_ = wait(3) { exists(q1.recovery!.fileURL) }
q1.save(completion: nil) // documento novo: painel de Salvar como
pump()
if let w = q1.window, let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .cancel) }
pump(0.2)
q1.saveAs(url: rootReal.appendingPathComponent("q1.txt"))
delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
let remaining = ((try? fm.contentsOfDirectory(atPath: exitDir.path)) ?? []).filter { $0.hasSuffix(".orkarec") }
check(remaining.isEmpty, "saída normal com tudo salvo: nenhuma cópia na pasta")
closeAll()

try? fm.removeItem(at: root)
print("\nD2: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
