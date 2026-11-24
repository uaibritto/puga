// Bloco 4, D1: documentos e janelas, em janelas de verdade.
// Novo, Abrir (Finder/Dock pelo evento de abertura, arrastar), arquivo já aberto,
// reaproveitamento do "Sem título" intocado, históricos independentes, Salvar como de um
// documento novo, abas nativas, Abrir recente, fechar e sair com vários documentos.

import AppKit
import QuartzCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("ok   \(what)") } else { failures += 1; print("FALHA \(what)") }
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("orka-d1-\(ProcessInfo.processInfo.processIdentifier)")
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
let delegate = AppDelegate()
app.delegate = delegate
delegate.recoveryDirectory = dir.appendingPathComponent("Recovery") // nunca a pasta real do usuário (D2)
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

// Recentes e alertas sem tocar nos do usuário.
nonisolated(unsafe) var recents: [URL] = []
nonisolated(unsafe) var alerts: [String] = []
delegate.recentURLs = { recents }
delegate.noteRecent = { url in recents.removeAll { $0 == url }; recents.insert(url, at: 0) }
delegate.clearRecents = { recents.removeAll() }
delegate.presentAlert = { alerts.append($0.messageText) }

@MainActor
func pump(_ seconds: Double = 0.03) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

@MainActor
func type(_ wc: DocumentWindowController, _ text: String) {
    wc.window?.makeKeyAndOrderFront(nil)
    wc.window?.makeFirstResponder(wc.textView.viewport)
    wc.textView.viewport.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    pump()
}

@MainActor
func contents(_ wc: DocumentWindowController) -> String {
    String(decoding: wc.textView.viewport.document?.contents ?? Data(), as: UTF8.self)
}

/// Fecha todas as janelas sem perguntar (entre os cenários).
@MainActor
func closeAll() {
    for wc in delegate.controllers { wc.window?.close() } // close() não pergunta (performClose pergunta)
    pump()
}

// ───── 1. Novo: documento sem arquivo, numeração "Sem título N" ─────
let n1 = delegate.newDocument()
pump()
check(n1.window?.title == "Sem título" && n1.window?.isVisible == true && n1.textView.viewport.document?.isUntitled == true && n1.isPristine,
      "Novo: janela \"Sem título\", vazia, sem arquivo")
check(n1.window?.representedURL == nil && n1.window?.isDocumentEdited == false, "Novo: sem arquivo na barra de título, sem marca de alterado")
let n2 = delegate.newDocument()
pump()
check(n2.window?.title == "Sem título 2" && delegate.controllers.count == 2, "Novo de novo: \"Sem título 2\", duas janelas")
check(n1.window?.tabbingIdentifier == "dev.orka.document" && n2.window?.tabbingIdentifier == n1.window?.tabbingIdentifier, "abas nativas: as janelas de documento têm o mesmo identificador de agrupamento")

// ───── 2. Históricos independentes ─────
type(n1, "alfa")
type(n2, "beta")
n1.window?.makeKeyAndOrderFront(nil)
n1.textView.viewport.undo(nil)
pump()
check(contents(n1).isEmpty && contents(n2) == "beta" && n2.textView.viewport.document?.canUndo == true, "⌘Z num documento não toca no outro")
check(n1.window?.isDocumentEdited == false && n2.window?.isDocumentEdited == true, "marca de alterado por janela")
check(n1.isPristine, "documento novo desfeito até o vazio volta a ser intocado (pode ser reaproveitado ao abrir)")

// ───── 3. Salvar um documento novo: pede nome e pasta; Salvar como grava e dá o arquivo ─────
var savedResult: Bool?
n2.save { savedResult = $0 }
pump()
check(n2.window?.attachedSheet is NSSavePanel, "salvar documento novo: abre o painel de Salvar como")
if let panel = n2.window?.attachedSheet { n2.window?.endSheet(panel, returnCode: .cancel) }
pump(0.2)
check(savedResult == false && n2.hasUnsavedChanges && contents(n2) == "beta", "cancelar o painel: nada gravado, alterações mantidas")
let savedURL = dir.appendingPathComponent("novo.txt")
n2.saveAs(url: savedURL)
pump()
check((try? String(contentsOf: savedURL, encoding: .utf8)) == "beta" && !n2.hasUnsavedChanges && n2.window?.title == "novo.txt" && n2.window?.representedURL?.lastPathComponent == "novo.txt",
      "Salvar como: arquivo gravado, título e ícone da barra de título com o nome")
check(recents.first?.lastPathComponent == "novo.txt", "Salvar como entra nos recentes")
type(n2, "!")
var saved2: Bool?
n2.save { saved2 = $0 }
pump()
check(saved2 == true && (try? String(contentsOf: savedURL, encoding: .utf8)) == "beta!" && n2.window?.attachedSheet == nil, "depois de ter arquivo, ⌘S grava direto")
let n3 = delegate.newDocument()
pump()
check(n3.window?.title == "Sem título 2", "o número de um documento que ganhou arquivo volta a ficar livre")
closeAll()

// ───── 4. Abrir: janela própria; arquivo já aberto vem para a frente; "Sem título" intocado é reaproveitado ─────
let a = write("a.txt", "arquivo a\n")
let b = write("b.txt", "arquivo b\n")
let fresh = delegate.newDocument()
pump()
let wa = delegate.open(url: a)
pump()
check(wa === fresh && delegate.controllers.count == 1 && wa?.window?.title == "a.txt" && contents(wa!) == "arquivo a\n", "abrir com um \"Sem título\" intocado na frente reaproveita a janela")
let wb = delegate.open(url: b)
pump()
check(wb !== wa && delegate.controllers.count == 2 && contents(wb!) == "arquivo b\n", "abrir outro arquivo: janela própria")
let again = delegate.open(url: a)
pump()
check(again === wa && delegate.controllers.count == 2 && (wa?.window?.orderedIndex ?? .max) < (wb?.window?.orderedIndex ?? .min),
      "abrir um arquivo já aberto traz a janela dele para a frente, sem segunda cópia")
let link = dir.appendingPathComponent("atalho-para-a.txt")
try! fm.createSymbolicLink(at: link, withDestinationURL: a)
check(delegate.open(url: link) === wa && delegate.controllers.count == 2, "o mesmo arquivo por um link simbólico também é reconhecido")
type(wa!, "X")
check(wa!.open(url: b) == false && contents(wa!).hasPrefix("X"), "uma janela com alterações não salvas nunca é substituída")
let bad = dir.appendingPathComponent("ruim.txt")
try! Data([0x61, 0xFF, 0xFE]).write(to: bad)
let before = delegate.controllers.count
alerts.removeAll()
let badResult = delegate.open(url: bad)
pump()
if let w = NSApp.keyWindow, let sheet = w.attachedSheet { alerts.append("folha"); w.endSheet(sheet) }
check(badResult == nil && delegate.controllers.count == before && !alerts.isEmpty, "arquivo que não abre (UTF-8 inválido): aviso, nenhuma janela vazia")
let recentNames = Set(recents.map { $0.lastPathComponent })
check(recentNames.isSuperset(of: ["a.txt", "b.txt"]) && !recentNames.contains("ruim.txt") && recents.allSatisfy { $0.path.hasPrefix("/private/") || !$0.path.hasPrefix("/var/") },
      "arquivos abertos entram nos recentes (pelo caminho real); o que falhou, não")
closeAll()

// ───── 5. Finder e Dock (evento de abertura): vários arquivos de uma vez ─────
let c = write("c.txt", "c\n"), d = write("d.txt", "d\n")
delegate.application(NSApp, open: [c, d])
pump()
check(delegate.controllers.count == 2 && Set(delegate.controllers.compactMap { $0.window?.title }) == ["c.txt", "d.txt"], "evento de abertura do Finder/Dock com 2 arquivos: 2 janelas")
let plist = NSDictionary(contentsOfFile: "app/Info.plist")
let types = (plist?["CFBundleDocumentTypes"] as? [[String: Any]])?.first
check((types?["LSItemContentTypes"] as? [String])?.contains("public.text") == true && types?["CFBundleTypeRole"] as? String == "Editor" && types?["LSHandlerRank"] as? String == "Alternate",
      "Info.plist: o Puga se oferece para texto (Editor, alternativa, sem tomar o padrão)")
closeAll()

// ───── 6. Arrastar arquivos para a janela ─────
final class FakeDrag: NSObject, NSDraggingInfo {
    let pb: NSPasteboard
    init(_ urls: [URL]) {
        pb = NSPasteboard(name: NSPasteboard.Name("orka-d1-arrastar-\(ProcessInfo.processInfo.processIdentifier)"))
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pb }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
let host = delegate.newDocument()
type(host, "texto que não pode sumir")
let e1 = write("e1.txt", "e1\n"), e2 = write("e2.txt", "e2\n")
check(host.textView.registeredDraggedTypes.contains(.fileURL), "a área de texto aceita arquivos arrastados")
let drag = FakeDrag([e1, e2])
check(host.textView.draggingEntered(drag) == .copy && host.textView.performDragOperation(drag), "soltar 2 arquivos na janela é aceito")
pump()
check(delegate.controllers.count == 3 && contents(host) == "texto que não pode sumir" && Set(delegate.controllers.compactMap { $0.window?.title }).isSuperset(of: ["e1.txt", "e2.txt"]),
      "arquivos soltos abrem em janelas próprias; o documento onde foram soltos fica intacto")
check(host.textView.draggingEntered(FakeDrag([])) == [], "arrastar algo que não é arquivo é recusado")
closeAll()

// ───── 7. Abas nativas: "+" cria uma aba; fechar uma aba com alterações pergunta ─────
let tabHost = delegate.newDocument()
pump()
let tab = delegate.newTab(in: tabHost)
pump()
check(tabHost.window?.tabbedWindows?.contains(tab.window!) == true && tab.window?.tabbedWindows?.count == 2, "\"+\" da barra de abas: documento novo como aba da mesma janela")
type(tab, "na aba")
check(tab.windowShouldClose(tab.window!) == false && tab.window?.attachedSheet != nil && tab.lastAlert?.messageText.contains("Sem título") == true,
      "fechar uma aba com alterações pergunta (com o nome do documento)")
tab.window?.endSheet(tab.window!.attachedSheet!, returnCode: .alertThirdButtonReturn)
pump()
check(tab.window?.isVisible == true && contents(tab) == "na aba", "Cancelar mantém a aba e o texto")
closeAll()

// ───── 8. Abrir recente ─────
recents = [a, b]
delegate.menuNeedsUpdate(delegate.recentMenu)
let items = delegate.recentMenu.items
check(items.count == 4 && items[0].title == "a.txt" && items[1].title == "b.txt" && items[2].isSeparatorItem && items[3].title == "Limpar menu", "menu Abrir recente lista os recentes e Limpar menu")
delegate.openRecentDocument(items[1])
pump()
check(delegate.controllers.first?.window?.title == "b.txt", "escolher um recente abre o arquivo")
delegate.clearRecentDocuments(nil)
delegate.menuNeedsUpdate(delegate.recentMenu)
check(recents.isEmpty && delegate.recentMenu.items.count == 1 && delegate.recentMenu.items[0].action == nil, "Limpar menu esvazia a lista (item desabilitado)")
closeAll()

// ───── 9. Sair com vários documentos alterados ─────
let q1 = delegate.newDocument(), q2 = delegate.newDocument(), q3 = delegate.newDocument()
type(q1, "um"); type(q3, "três")
pump()
check(delegate.applicationShouldTerminate(NSApp) == .terminateLater && q1.window?.attachedSheet != nil, "sair com alterados: pergunta (o primeiro alterado)")
q1.window?.endSheet(q1.window!.attachedSheet!, returnCode: .alertSecondButtonReturn) // Não salvar
pump()
check(q2.window?.attachedSheet == nil && q3.window?.attachedSheet != nil, "depois, o próximo alterado (o intocado não pergunta)")
q3.window?.endSheet(q3.window!.attachedSheet!, returnCode: .alertThirdButtonReturn) // Cancelar (o app não sai)
pump()
check(q1.window?.isVisible == true && q3.window?.isVisible == true && contents(q3) == "três", "Cancelar em qualquer um: nada fecha, nenhum texto perdido")
// Revisão completa: Não salvar nos dois → pode sair (sem encerrar o processo de teste).
var reviewed: Bool?
let pendingNow = delegate.controllers.filter(\.hasUnsavedChanges)
check(pendingNow.count == 1 && pendingNow.first === q3, "\"Não salvar\" já decidido não pergunta de novo: falta só o terceiro")
delegate.reviewUnsaved(pendingNow[...]) { reviewed = $0 }
q3.window?.endSheet(q3.window!.attachedSheet!, returnCode: .alertSecondButtonReturn)
pump()
check(reviewed == true, "todos decididos: pode sair")
// Salvar num documento novo durante a saída abre o Salvar como; cancelar o painel cancela a saída.
let q4 = delegate.newDocument()
type(q4, "quatro")
var reviewed4: Bool?
delegate.reviewUnsaved([q4][...]) { reviewed4 = $0 }
q4.window?.endSheet(q4.window!.attachedSheet!, returnCode: .alertFirstButtonReturn) // Salvar
pump(0.2)
check(q4.window?.attachedSheet is NSSavePanel, "Salvar um documento novo ao sair: painel de Salvar como")
q4.window?.endSheet(q4.window!.attachedSheet!, returnCode: .cancel)
pump(0.2)
check(reviewed4 == false && q4.hasUnsavedChanges, "cancelar o painel cancela a saída, texto mantido")
closeAll()
check(delegate.applicationShouldTerminate(NSApp) == .terminateNow, "sem alterados: sai direto")

print("\nD1: \(passes) ok, \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
