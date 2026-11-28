// Bloco 8, P5: explorador de projetos na interface, em janelas de verdade, com o laço
// principal real, o núcleo, a fronteira, a camada e os adaptadores de observação reais.
// Cobre: abrir pasta, árvore e ordem do Finder, expandir e recolher, itens ocultados pelo
// Puga, abrir arquivo como aba do projeto, mudanças externas com seleção e rolagem
// preservadas, estados (carregando, demorando, verificando, erro, pasta vazia,
// possivelmente desatualizada, volume que não responde, pasta não encontrada), teclado,
// acessibilidade, pasta ampla (imagem APFS), "Fechar projeto" e desempenho.

import AppKit
import Darwin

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
func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

func touch(_ path: String) { close(open(path, O_CREAT | O_WRONLY, 0o644)) }
func touchBytes(_ dir: String, _ name: Data) {
    var p = Data(dir.utf8); p.append(UInt8(ascii: "/")); p.append(name); p.append(0)
    _ = p.withUnsafeBytes { close(open($0.bindMemory(to: CChar.self).baseAddress!, O_CREAT | O_WRONLY, 0o644)) }
}
func openFDs() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }

func hdiutil(_ args: [String]) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit(); return p.terminationStatus == 0
}

/// Observador do laço principal: maior intervalo entre batidas de 1 ms (pausa da thread
/// principal).
@MainActor
final class StallMeter {
    private var last = ProcessInfo.processInfo.systemUptime
    private(set) var maxGap = 0.0
    private var timer: Timer?
    func start() {
        last = ProcessInfo.processInfo.systemUptime
        maxGap = 0
        let t = Timer(timeInterval: 0.001, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.maxGap = max(self.maxGap, now - self.last)
                self.last = now
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    /// Para depois de mais uma volta do laço (a última pausa também conta).
    func stop() -> Double { spin(0.02); timer?.invalidate(); timer = nil; return maxGap }
}

let fm = FileManager.default
let tmp = NSTemporaryDirectory() + "orka-p5-\(getpid())"
try? fm.removeItem(atPath: tmp)
try! fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
let base = String(cString: realpath(tmp, nil)!)
defer { try? fm.removeItem(atPath: base) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
delegate.recoveryDirectory = URL(fileURLWithPath: base + "/Recovery") // nunca a pasta real (D2)
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
nonisolated(unsafe) var recents: [URL] = []
nonisolated(unsafe) var alerts: [String] = []
delegate.recentURLs = { recents }
delegate.noteRecent = { url in recents.removeAll { $0 == url }; recents.insert(url, at: 0) }
delegate.clearRecents = { recents.removeAll() }
delegate.presentAlert = { alerts.append($0.messageText) }
// Parâmetros de teste (os provisórios do app não são usados aqui).
delegate.projectObservation = ProjectObservationSettings(relistInterval: 0.05, rootCheckInterval: 0.3, rootCheckTimeout: 1.0)
delegate.projectMaxConcurrentListings = 4
delegate.projectBudget = ProjectDescriptorBudget(capacity: 64)
for wc in delegate.controllers { wc.window?.close() } // o documento novo do lançamento
spin(0.05)

nonisolated(unsafe) var listingDelay = 0.0

@MainActor
func openProject(_ path: String) -> DocumentWindowController {
    let wc = delegate.open(url: URL(fileURLWithPath: path))!
    let tree = wc.project!.tree
    check(waitUntil { tree.isOpen && tree.root.listed }, "projeto aberto e raiz listada: \(path.split(separator: "/").last ?? "")")
    tree.session.setListingHookForTests { if listingDelay > 0 { Thread.sleep(forTimeInterval: listingDelay) } }
    wc.window?.displayIfNeeded()
    return wc
}

@MainActor
func sidebar(_ wc: DocumentWindowController) -> ProjectSidebarController { wc.sidebar! }

/// Linhas visíveis da árvore, como texto (nome ou estado do placeholder), com o nível.
@MainActor
func rowTexts(_ sb: ProjectSidebarController) -> [String] {
    (0..<sb.outline.numberOfRows).map { r in
        let item = sb.outline.item(atRow: r)
        let indent = String(repeating: "  ", count: sb.outline.level(forRow: r))
        if let n = item as? ProjectNode { return indent + n.displayName }
        if let p = item as? ProjectPlaceholder, let o = p.owner { return indent + "[" + sb.tree.placeholderText(o) + "]" }
        return indent + "?"
    }
}

@MainActor
func child(_ sb: ProjectSidebarController, _ parent: ProjectNode, _ name: String) -> ProjectNode? {
    let bytes = Data(name.utf8)
    return parent.children.first { $0.name == bytes }
}

@MainActor
func cellLabel(_ sb: ProjectSidebarController, _ item: Any) -> String? {
    let row = sb.outline.row(forItem: item)
    guard row >= 0 else { return nil }
    return (sb.outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? ProjectCellView)?.accessibilityLabel()
}

/// Ordem esperada, calculada à parte com a comparação do sistema (T2): pastas primeiro.
func finderOrder(_ items: [(String, Bool)]) -> [String] {
    let folders = (items.filter { $0.1 }.map(\.0) as NSArray).sortedArray(using: #selector(NSString.localizedStandardCompare(_:))) as! [String]
    let files = (items.filter { !$0.1 }.map(\.0) as NSArray).sortedArray(using: #selector(NSString.localizedStandardCompare(_:))) as! [String]
    return folders + files
}

@MainActor
func key(_ wc: DocumentWindowController, code: UInt16, chars: String, flags: NSEvent.ModifierFlags = []) {
    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: wc.window!.windowNumber, context: nil, characters: chars,
                             charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    sidebar(wc).outline.keyDown(with: e)
    spin(0.02)
}

let fdBaseline = openFDs()

// ═════ 1. Abrir pasta: janela de projeto, barra lateral, ordem do Finder ═════
let r1 = base + "/projeto"
for d in ["src/modulo", "docs", "Zeta", "alfa 10", "alfa 2", ".git/objects", "vazia", "fechada"] {
    try! fm.createDirectory(atPath: r1 + "/" + d, withIntermediateDirectories: true)
}
for f in ["main.rs", "b.txt", "A.txt", "arquivo 10.md", "arquivo 2.md", ".DS_Store", ".env", "Ébano.txt", "zz.txt"] { touch(r1 + "/" + f) }
for i in 0..<30 { touch(r1 + "/src/f\(i).rs") }
touch(r1 + "/src/modulo/fundo.rs")
try! fm.createDirectory(atPath: r1 + "/profundo/a/b/c", withIntermediateDirectories: true)
touch(r1 + "/profundo/a/b/c/alvo.rs")
touch(r1 + "/.git/HEAD")
let nfc = Data("café-nfc.txt".precomposedStringWithCanonicalMapping.utf8)
let nfd = Data("cafe\u{301}-nfd.txt".utf8)
touchBytes(r1, nfc)
touchBytes(r1, nfd)
symlink(r1 + "/docs", r1 + "/link-docs")
chmod(r1 + "/fechada", 0)

let w1 = openProject(r1)
let sb1 = sidebar(w1)
let t1 = w1.project!.tree
check(w1.window?.isVisible == true && w1.window?.contentViewController is NSSplitViewController, "janela de projeto com barra lateral nativa (NSSplitViewController)")
check(w1.window?.title == "projeto", "título: nome da pasta (\(w1.window?.title ?? "nil"))")
check(w1.window?.tabbingIdentifier.hasPrefix("dev.orka.project.") == true && w1.window?.tabbingIdentifier != "dev.orka.document",
      "abas do projeto com agrupamento próprio (não se misturam com documentos soltos)")
check(recents.first?.path == r1, "pasta entra nos recentes")
check(sb1.outline.style == .sourceList, "estilo de lista lateral")

let rootNames = rowTexts(sb1)
var expected: [(String, Bool)] = [("src", true), ("docs", true), ("Zeta", true), ("alfa 10", true), ("alfa 2", true), ("vazia", true), ("fechada", true), ("profundo", true)]
for f in ["main.rs", "b.txt", "A.txt", "arquivo 10.md", "arquivo 2.md", ".env", "Ébano.txt", "zz.txt", "link-docs"] { expected.append((f, false)) }
// NFC e NFD: dois itens distintos (RB4); a comparação do Finder os iguala, e o empate é pelos bytes.
let order = finderOrder(expected)
let rootWithoutCafe = rootNames.filter { !$0.hasPrefix("caf") }
check(rootWithoutCafe == order, "ordem do Finder, pastas primeiro (comparação do sistema, T2)")
if rootWithoutCafe != order { print("     obtido:   \(rootWithoutCafe)\n     esperado: \(order)") }
let cafes = t1.root.children.filter { $0.displayName.hasPrefix("caf") }
check(cafes.count == 2 && Set(cafes.map(\.name)) == [nfc, nfd], "NFC e NFD: dois itens, com os bytes do disco (RB4)")
check(!rootNames.contains(".git") && !rootNames.contains(".DS_Store") && rootNames.contains(".env"),
      "D4: .git e .DS_Store fora da navegação; outros ocultos (.env) aparecem")
check(t1.root.children.contains { $0.displayName == ".git" }, "os ocultados pelo Puga continuam no modelo")

// Itens ocultados pelo Puga: por janela, sem persistir.
let viewMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Visualizar" }?.submenu
let hiddenItem = viewMenu?.items.first { $0.action == #selector(DocumentWindowController.toggleHiddenItems(_:)) }
check(hiddenItem?.keyEquivalent == "." && hiddenItem?.keyEquivalentModifierMask == [.command, .shift], "menu Visualizar: \"Mostrar itens ocultados pelo Puga\" com ⇧⌘.")
_ = sb1.validateMenuItem(hiddenItem!)
check(hiddenItem?.state == .off, "marca desligada por padrão")
w1.toggleHiddenItems(nil)
spin(0.02)
check(rowTexts(sb1).contains(".git") && rowTexts(sb1).contains(".DS_Store"), "mostrar itens ocultados: .git e .DS_Store aparecem")
_ = sb1.validateMenuItem(hiddenItem!)
check(hiddenItem?.state == .on, "marca ligada")
w1.toggleHiddenItems(nil)
spin(0.02)
check(!rowTexts(sb1).contains(".git"), "ocultar de novo")

// Links: não expansíveis (D7).
let link = child(sb1, t1.root, "link-docs")!
check(link.kind == .symlink && !sb1.outline.isExpandable(link), "link para pasta aparece como link e não é expansível")

// ═════ 2. Expandir e recolher ═════
let src = child(sb1, t1.root, "src")!
sb1.outline.expandItem(src)
check(waitUntil { src.listed && sb1.outline.isItemExpanded(src) }, "expandir: pasta listada e expandida")
check(sb1.outline.numberOfRows == rootNames.count + 31, "filhos na árvore (31)")
let srcKids = (0..<sb1.outline.numberOfRows).compactMap { sb1.outline.item(atRow: $0) as? ProjectNode }.filter { $0.parent === src }.map(\.displayName)
check(srcKids == finderOrder([("modulo", true)] + (0..<30).map { ("f\($0).rs", false) }), "ordem do Finder na subpasta (f2 antes de f10)")
let modulo = child(sb1, src, "modulo")!
sb1.outline.expandItem(modulo)
check(waitUntil { modulo.listed }, "subpasta expandida")
sb1.outline.collapseItem(src)
spin(0.05)
check(!src.expanded && sb1.outline.numberOfRows == rootNames.count, "recolher: filhos fora da árvore; projeto comum mantém o modelo")
let listingsBefore = t1.session.appliedResults
sb1.outline.expandItem(src)
spin(0.1)
check(sb1.outline.isItemExpanded(modulo) && t1.session.appliedResults == listingsBefore, "expandir de novo: aparece na hora, sem nova leitura, com a subpasta ainda expandida")

// Pasta vazia e sem permissão: nunca lista vazia confundida com erro (RB6).
let vazia = child(sb1, t1.root, "vazia")!
sb1.outline.expandItem(vazia)
check(waitUntil { rowTexts(sb1).contains("  [Pasta vazia]") }, "pasta vazia: linha \"Pasta vazia\"")
let fechada = child(sb1, t1.root, "fechada")!
sb1.outline.expandItem(fechada)
check(waitUntil { rowTexts(sb1).contains("  [Sem permissão]") }, "sem permissão: linha \"Sem permissão\", não pasta vazia")
check(fechada.status == .error(.permissionDenied) && cellLabel(sb1, fechada) == "fechada, pasta, Sem permissão", "rótulo de acessibilidade com o estado")
sb1.outline.collapseItem(vazia)
sb1.outline.collapseItem(fechada)

// ═════ 3. Abrir arquivo como aba do projeto; já aberto, vem para a frente ═════
let mainRS = child(sb1, t1.root, "main.rs")!
sb1.outline.selectRowIndexes([sb1.outline.row(forItem: mainRS)], byExtendingSelection: false)
key(w1, code: 36, chars: "\r") // Return abre
check(w1.filePath == r1 + "/main.rs", "Return abre o arquivo na aba do projeto ainda sem documento")
check(w1.window?.title == "main.rs" && w1.window?.subtitle == "projeto", "título do arquivo e subtítulo do projeto")
let bTxt = child(sb1, t1.root, "b.txt")!
let w2 = delegate.openFromProject(bTxt, in: w1)!
spin(0.05)
check(w2 !== w1 && w2.project === w1.project && w1.window?.tabbedWindows?.contains(w2.window!) == true, "segundo arquivo: aba nova no grupo do projeto")
check(w2.sidebar != nil && w2.sidebar !== sb1 && w2.window?.tabbingIdentifier == w1.window?.tabbingIdentifier, "cada aba tem a própria barra lateral, ligada à mesma árvore")
let count = delegate.controllers.count
_ = delegate.openFromProject(mainRS, in: w2)
spin(0.02)
check(delegate.controllers.count == count && w1.window?.tabGroup?.selectedWindow === w1.window, "arquivo já aberto: a aba dele vem para a frente, sem cópia")
let cafeNFC = cafes.first { $0.name == nfc }!
let w3 = delegate.openFromProject(cafeNFC, in: w1)
spin(0.02)
var nfcPath = Data(r1.utf8); nfcPath.append(UInt8(ascii: "/")); nfcPath.append(nfc)
check(w3?.filePath.map { Data($0.utf8) } == nfcPath, "nome NFC aberto pelos bytes, sem virar NFD (RB4)")
// Arquivo de fora do projeto: abre como hoje, fora das abas do projeto.
try! Data("x".utf8).write(to: URL(fileURLWithPath: base + "/solto.txt"))
w1.window?.makeKeyAndOrderFront(nil)
let loose = delegate.open(url: URL(fileURLWithPath: base + "/solto.txt"))!
check(loose.project == nil && loose.window?.tabbingIdentifier == "dev.orka.document", "arquivo fora do projeto: documento solto, como antes")
loose.window?.close()
w3?.window?.close()
spin(0.05)

// Expansão compartilhada entre as abas do projeto (o modelo é um só).
let sb2 = sidebar(w2)
check(sb2.outline.isItemExpanded(src), "a outra aba mostra a mesma expansão")
let docs = child(sb1, t1.root, "docs")!
sb2.outline.expandItem(docs)
check(waitUntil { sb1.outline.isItemExpanded(docs) }, "expandir numa aba expande na outra")
sb2.outline.collapseItem(docs)
check(waitUntil { !sb1.outline.isItemExpanded(docs) }, "recolher numa aba recolhe na outra")
w2.window?.close()
spin(0.05)

// Teclado: setas expandem e recolhem; busca por digitação.
sb1.outline.selectRowIndexes([sb1.outline.row(forItem: docs)], byExtendingSelection: false)
w1.window?.makeFirstResponder(sb1.outline)
key(w1, code: 124, chars: String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!), flags: [.function, .numericPad])
check(waitUntil { docs.expanded && sb1.outline.isItemExpanded(docs) }, "→ expande a pasta selecionada")
key(w1, code: 123, chars: String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!), flags: [.function, .numericPad])
check(!docs.expanded && !sb1.outline.isItemExpanded(docs), "← recolhe")
let selBefore = sb1.outline.selectedRow
key(w1, code: 125, chars: String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!), flags: [.function, .numericPad])
check(sb1.outline.selectedRow == selBefore + 1, "↓ desce uma linha")
check(sb1.outlineView(sb1.outline, typeSelectStringFor: nil, item: mainRS) == "main.rs", "busca por digitação pelo nome exibido")

// Acessibilidade (critério 9).
check(sb1.outline.accessibilityLabel() == "Arquivos do projeto", "árvore com rótulo de acessibilidade")
check(cellLabel(sb1, src) == "src, pasta" && cellLabel(sb1, mainRS) == "main.rs, arquivo" && cellLabel(sb1, link) == "link-docs, link simbólico",
      "linhas com nome e tipo no rótulo")
check(sb1.outline.accessibilityRole() == .outline, "papel de árvore (outline) para o VoiceOver")

// ═════ 4. Mudanças externas: na árvore em até ~1 s, seleção e rolagem preservadas ═════
var t = Date()
touch(r1 + "/src/novo.rs")
check(waitUntil(5) { rowTexts(sb1).contains("  novo.rs") }, "criação externa aparece na árvore")
measure(String(format: "mudança externa na árvore: %.0f ms (critério 5: até ~1 s)", Date().timeIntervalSince(t) * 1000))
let novo = child(sb1, src, "novo.rs")!
sb1.outline.selectRowIndexes([sb1.outline.row(forItem: novo)], byExtendingSelection: false)
try! fm.moveItem(atPath: r1 + "/src/novo.rs", toPath: r1 + "/src/renomeado.rs")
check(waitUntil(5) { rowTexts(sb1).contains("  renomeado.rs") && !rowTexts(sb1).contains("  novo.rs") }, "renomear: a linha muda de nome")
check(novo.displayName == "renomeado.rs" && sb1.selectedNodes.first === novo, "renomear: o mesmo item, ainda selecionado")
try! fm.moveItem(atPath: r1 + "/src/modulo", toPath: r1 + "/src/modulo2")
check(waitUntil(5) { modulo.displayName == "modulo2" }, "pasta expandida renomeada: o mesmo nó")
check(waitUntil { sb1.outline.isItemExpanded(modulo) && rowTexts(sb1).contains("    fundo.rs") }, "continua expandida, com os filhos")
try! Data("x".utf8).write(to: URL(fileURLWithPath: r1 + "/main.rs"), options: .atomic)
spin(0.5)
check(child(sb1, t1.root, "main.rs") === mainRS, "salvamento atômico: o mesmo item (substituição no lugar)")
try! fm.removeItem(atPath: r1 + "/zz.txt")
check(waitUntil(5) { !rowTexts(sb1).contains("zz.txt") }, "apagar: a linha sai")
check(sb1.selectedNodes.first === novo, "seleção preservada durante as mudanças")

// Rolagem preservada: arquivos novos acima do que está na tela.
let big = r1 + "/muitos"
try! fm.createDirectory(atPath: big, withIntermediateDirectories: true)
for i in 0..<400 { touch(big + "/m\(String(format: "%03d", i)).txt") }
let muitos = child(sb1, t1.root, "muitos") ?? { _ = waitUntil(5) { child(sb1, t1.root, "muitos") != nil }; return child(sb1, t1.root, "muitos")! }()
sb1.outline.expandItem(muitos)
check(waitUntil { muitos.listed && muitos.children.count == 400 }, "pasta com 400 itens expandida")
w1.window?.displayIfNeeded()
let target = muitos.children[200]
sb1.outline.scrollRowToVisible(sb1.outline.row(forItem: target))
sb1.outline.selectRowIndexes([sb1.outline.row(forItem: target)], byExtendingSelection: false)
w1.window?.displayIfNeeded()
let topBefore = sb1.outline.item(atRow: sb1.outline.rows(in: sb1.outline.visibleRect).location) as AnyObject
for i in 0..<20 { touch(big + "/a\(i).txt") }
check(waitUntil(5) { muitos.children.count == 420 }, "20 arquivos novos acima da área visível")
w1.window?.displayIfNeeded()
let topAfter = sb1.outline.item(atRow: sb1.outline.rows(in: sb1.outline.visibleRect).location) as AnyObject
check(topAfter === topBefore, "rolagem preservada: a mesma linha no topo")
check(sb1.selectedNodes.first === target, "seleção preservada")
sb1.outline.collapseItem(muitos)

// Captura da janela (conferência visual; só se ORKA_SNAPSHOT apontar uma pasta).
@MainActor
func snapshot(_ wc: DocumentWindowController, _ name: String) {
    guard let dir = ProcessInfo.processInfo.environment["ORKA_SNAPSHOT"], let view = wc.window?.contentView?.superview else { return }
    wc.window?.displayIfNeeded()
    spin(0.3)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(wc.window!.windowNumber)", dir + "/" + name + ".png"]
    try? p.run(); p.waitUntilExit()
    _ = view
}
snapshot(w1, "arvore")

// ═════ 5. Estados com limiar: carregando, demorando, verificando ═════
try! fm.createDirectory(atPath: r1 + "/lenta", withIntermediateDirectories: true)
check(waitUntil(5) { child(sb1, t1.root, "lenta") != nil }, "pasta nova aparece")
let docsNode = child(sb1, t1.root, "lenta")!
listingDelay = 0.9
sb1.outline.expandItem(docsNode)
spin(0.15)
check(!rowTexts(sb1).contains("  [Carregando…]"), "antes de 300 ms: nada de \"Carregando…\" (sem piscar)")
check(waitUntil(1) { rowTexts(sb1).contains("  [Carregando…]") }, "listagem demorada: \"Carregando…\" depois de 300 ms")
check(cellLabel(sb1, docsNode.placeholder) == "Carregando…", "estado lido pelo VoiceOver")
check(waitUntil(3) { docsNode.listed && rowTexts(sb1).contains("  [Pasta vazia]") }, "terminou: o conteúdo real (pasta vazia)")
sb1.outline.collapseItem(docsNode)
listingDelay = 0
let zeta = child(sb1, t1.root, "Zeta")!
listingDelay = 5.8
sb1.outline.expandItem(zeta)
check(waitUntil(7) { rowTexts(sb1).contains("  [Demorando…]") }, "mais de 5 s: \"Demorando…\", mantendo o carregamento")
check(!zeta.listed && !rowTexts(sb1).contains("  [Pasta vazia]"), "demora nunca vira pasta vazia (RB6)")
listingDelay = 0
check(waitUntil(3) { zeta.listed }, "a listagem lenta termina e é usada")
sb1.outline.collapseItem(zeta)
spin(0.1)
// Verificando: perda de eventos com a releitura retida.
listingDelay = 0.9
t1.session.injectFSEventsForTests([ProjectFSEvent(path: Data(r1.utf8), flags: UInt32(kFSEventStreamEventFlagUserDropped))])
check(waitUntil(1.5) { t1.header == .verifying && sb1.headerLabel.stringValue == "Verificando…" }, "perda: \"Verificando…\" no cabeçalho depois de 300 ms")
check(waitUntil(1) { src.status == .verifying && cellLabel(sb1, src) == "src, pasta, Verificando…" }, "pasta expandida: \"Verificando…\" na linha")
listingDelay = 0
check(waitUntil(4) { t1.header == .none && src.status == .none }, "releitura terminada: estados somem")

// ═════ 6. Raiz: não responde, movida, apagada ═════
nonisolated(unsafe) var holdCheck = false
t1.session.setRootCheckHookForTests { while holdCheck { usleep(5000) } }
holdCheck = true
check(waitUntil(1.5) { t1.header == .verifying }, "conferência presa: \"Verificando…\" antes do tempo limite")
check(waitUntil(3) { t1.header == .root(.notResponding) }, "tempo limite: \"O volume não responde\"")
check(sb1.headerLabel.stringValue.hasPrefix("O volume não responde") && sb1.outline.alphaValue < 1, "árvore esmaecida: não é apresentada como atual (C4)")
snapshot(w1, "nao-responde")
check(sb1.retryButton.isHidden && !t1.canRetryRoot, "sem \"Tentar de novo\" com a conferência pendente (C4)")
check(child(sb1, t1.root, "src") === src && src.children.count > 0, "o modelo não é apagado")
holdCheck = false
check(waitUntil(3) { t1.header == .none && sb1.outline.alphaValue == 1 }, "a raiz responde: estado normal")
t1.session.setRootCheckHookForTests(nil)

// ═════ 6b. Revelar o arquivo atual na árvore (seção 2, item 8) ═════
let revealMenu = viewMenu?.items.first { $0.action == #selector(DocumentWindowController.revealInProject(_:)) }
check(revealMenu?.keyEquivalent == "j" && revealMenu?.keyEquivalentModifierMask == [.command, .shift], "menu Visualizar: \"Revelar na barra lateral\" com ⇧⌘J")
let profundo = child(sb1, t1.root, "profundo")!
check(!profundo.expanded, "pasta do caminho ainda recolhida")
check(w1.open(url: URL(fileURLWithPath: r1 + "/profundo/a/b/c/alvo.rs")), "arquivo fundo aberto na aba do projeto")
check(w1.projectComponents == ["profundo", "a", "b", "c", "alvo.rs"].map { Data($0.utf8) } && w1.validateMenuItem(revealMenu!),
      "componentes do arquivo relativos à raiz, em bytes; menu habilitado")
listingDelay = 0.4 // cada pasta do caminho demora: a revelação espera cada listagem
let s1Split = w1.window?.contentViewController as? NSSplitViewController
s1Split?.splitViewItems.first?.isCollapsed = true
spin(0.1)
w1.revealInProject(nil)
check(waitUntil(6) { sb1.selectedNodes.first?.displayName == "alvo.rs" && !sb1.isRevealing }, "revelar: pastas do caminho expandidas uma a uma e o arquivo selecionado")
listingDelay = 0
let alvo = sb1.selectedNodes.first
check(s1Split?.splitViewItems.first?.isCollapsed == false, "a barra lateral oculta volta a aparecer")
check(["profundo", "a", "b", "c"].allSatisfy { n in
    var node: ProjectNode? = alvo?.parent
    while let x = node, x.displayName != n { node = x.parent }
    return node?.expanded == true && sb1.outline.isItemExpanded(node!)
}, "cada pasta do caminho expandida no modelo e na árvore")
w1.window?.displayIfNeeded()
check(alvo.map { sb1.outline.rows(in: sb1.outline.visibleRect).contains(sb1.outline.row(forItem: $0)) } == true, "a linha do arquivo fica visível")
// Arquivo dentro de um item ocultado pelo Puga: o pedido explícito mostra os ocultados.
check(w1.open(url: URL(fileURLWithPath: r1 + "/.git/HEAD")), "arquivo dentro de .git aberto")
var revealed: ProjectNode?? = .none
sb1.reveal(w1.projectComponents!) { revealed = .some($0) }
check(waitUntil(3) { revealed != nil } && revealed??.displayName == "HEAD" && sb1.showsHiddenItems, "dentro de .git: os itens ocultados passam a aparecer e o arquivo é revelado")
w1.toggleHiddenItems(nil)
// Caminho que não existe na árvore: para sem selecionar nada.
revealed = .none
sb1.reveal([Data("nao-existe".utf8), Data("x.rs".utf8)]) { revealed = .some($0) }
check(waitUntil(2) { revealed != nil } && revealed! == nil && !sb1.isRevealing, "nome que não está na pasta: a revelação para sem erro")
// Pasta sem permissão no caminho: para no erro, sem laço.
revealed = .none
sb1.reveal([Data("fechada".utf8), Data("x.rs".utf8)]) { revealed = .some($0) }
check(waitUntil(3) { revealed != nil } && revealed! == nil, "pasta sem permissão no caminho: a revelação para")
// Documento solto: sem projeto, nada a revelar.
let looseReveal = delegate.open(url: URL(fileURLWithPath: base + "/solto.txt"))!
check(looseReveal.projectComponents == nil && !looseReveal.validateMenuItem(revealMenu!), "documento fora de projeto: menu desabilitado")
looseReveal.window?.close()
spin(0.05)

// Fecha o primeiro projeto (todas as abas): encerrado, sem receber mais nada.
for wc in delegate.controllers where wc.project === w1.project { wc.window?.close() }
spin(0.1)
check(t1.isClosed && delegate.projects.isEmpty, "fechar todas as abas encerra o projeto")
let batchesAtClose = t1.session.deliveredBatches
touch(r1 + "/src/depois.rs")
spin(0.5)
check(t1.session.deliveredBatches == batchesAtClose, "projeto encerrado: nada mais é entregue")

// ═════ 7. Pasta ampla (raiz de volume, imagem APFS): kqueue, orçamento, ⌥-clique, C5 ═════
let dmg = base + "/amplo.dmg", mnt = base + "/mnt"
try? fm.createDirectory(atPath: mnt, withIntermediateDirectories: true)
if hdiutil(["create", "-quiet", "-size", "32m", "-fs", "APFS", "-volname", "ORKAP5", dmg]) && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mnt, dmg]) {
    for d in ["p1/fundo/mais", "p2", "p3", "p4"] { try! fm.createDirectory(atPath: mnt + "/" + d, withIntermediateDirectories: true) }
    touch(mnt + "/p1/a.txt")
    let budgetBefore = delegate.projectBudget
    delegate.projectBudget = ProjectDescriptorBudget(capacity: 3)
    let wv = openProject(mnt)
    let sv = sidebar(wv)
    let tv = wv.project!.tree
    check(tv.isBroad && !sv.outline.expandsChildrenRecursively, "raiz de volume: pasta ampla")
    let p1 = child(sv, tv.root, "p1")!, p2 = child(sv, tv.root, "p2")!, p3 = child(sv, tv.root, "p3")!
    // ⌥-clique (expandir com descendentes) equivale à expansão normal.
    sv.outline.expandItem(p1, expandChildren: true)
    check(waitUntil { p1.listed }, "⌥-clique: a pasta é listada")
    spin(0.2)
    let fundo = child(sv, p1, "fundo")!
    check(!fundo.expanded && !sv.outline.isItemExpanded(fundo) && fundo.folder == nil, "⌥-clique numa pasta ampla não expande descendentes (C5)")
    sv.outline.expandItem(p2)
    sv.outline.expandItem(p3)
    check(waitUntil { p2.listed && p3.listed }, "mais duas pastas")
    check(waitUntil { p3.status == .possiblyStale }, "além do orçamento: \"Possivelmente desatualizada\" na linha")
    snapshot(wv, "ampla")
    check(cellLabel(sv, p3) == "p3, pasta, Possivelmente desatualizada", "estado no rótulo de acessibilidade")
    // Atualizar com descritor livre: passa a ser observada.
    sv.outline.collapseItem(p2)
    spin(0.1)
    sv.outline.selectRowIndexes([sv.outline.row(forItem: p3)], byExtendingSelection: false)
    sv.refreshSelectedFolder(nil)
    check(waitUntil(3) { p3.status == .none && p3.state?.observation == .observed }, "\"Atualizar\": relida e observada")
    touch(mnt + "/p3/novo.txt")
    check(waitUntil(3) { child(sv, p3, "novo.txt") != nil }, "kqueue: mudança na pasta observada aparece")
    // Recolher descarta descendentes; expandir de novo relê (C5).
    sv.outline.expandItem(fundo)
    check(waitUntil { fundo.listed }, "subpasta expandida")
    let appliedBefore = tv.session.appliedResults
    sv.outline.collapseItem(p1)
    spin(0.1)
    check(p1.folder == nil && p1.children.isEmpty && fundo.folder == nil, "recolher numa pasta ampla descarta a pasta e os descendentes")
    sv.outline.expandItem(p1)
    check(waitUntil { p1.listed }, "expandir de novo")
    check(tv.session.appliedResults > appliedBefore && !(child(sv, p1, "fundo")?.expanded ?? true), "nova leitura; subpasta volta recolhida")
    wv.window?.close()
    spin(0.2)
    check(delegate.projectBudget.inUse == 0 && tv.isClosed, "fechar a única aba encerra o projeto e devolve o orçamento")
    delegate.projectBudget = budgetBefore
    _ = hdiutil(["detach", "-quiet", "-force", mnt])
} else {
    check(false, "imagem APFS para a pasta ampla (hdiutil)")
}

// ═════ 7b. Regras de exclusão (ADR 0007, E2): esmaecidos, dica, VoiceOver, reclassificação ═════
/// Grava no mesmo arquivo (mesmo identificador): a pasta não muda, só o conteúdo.
func writeInPlace(_ path: String, _ text: String) {
    let h = FileHandle(forWritingAtPath: path)!
    try! h.truncate(atOffset: 0)
    h.write(Data(text.utf8))
    try! h.close()
}
func inode(_ path: String) -> UInt64 { var st = stat(); stat(path, &st); return UInt64(st.st_ino) }
@MainActor
func cellView(_ sb: ProjectSidebarController, _ item: Any) -> ProjectCellView? {
    let row = sb.outline.row(forItem: item)
    guard row >= 0 else { return nil }
    return sb.outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? ProjectCellView
}
@MainActor
func dimmed(_ sb: ProjectSidebarController, _ n: ProjectNode) -> Bool { cellView(sb, n)?.textField?.textColor == .secondaryLabelColor }

let r2 = base + "/regras"
for d in ["target/debug", "src", ".git/objects"] { try! fm.createDirectory(atPath: r2 + "/" + d, withIntermediateDirectories: true) }
for f in ["a.log", "keep.log", "src/main.rs", "src/b.log", "target/debug/app", "target/x.txt", ".env", ".DS_Store", ".git/HEAD"] { touch(r2 + "/" + f) }
try! "target/\n*.log\n!keep.log\n".write(toFile: r2 + "/.gitignore", atomically: false, encoding: .utf8)
try! "!*\n".write(toFile: r2 + "/target/.gitignore", atomically: false, encoding: .utf8)
let we = openProject(r2)
let se = sidebar(we)
let te = we.project!.tree
let eTarget = child(se, te.root, "target")!, eLog = child(se, te.root, "a.log")!, eKeep = child(se, te.root, "keep.log")!
let eEnv = child(se, te.root, ".env")!, eSrc = child(se, te.root, "src")!
check(eTarget.exclusion == .excluded && eLog.exclusion == .excluded && eKeep.exclusion == .included, "classificação do núcleo: excluídos e incluído por negação")
check(eEnv.exclusion == .none && !dimmed(se, eEnv), "oculto com ponto (.env): sem marca (Q5)")
check(dimmed(se, eTarget) && dimmed(se, eLog) && !dimmed(se, eKeep) && !dimmed(se, eSrc), "excluídos esmaecidos; os demais com a cor normal")
check(cellView(se, eTarget)?.toolTip == "Corresponde à regra `target/` em .gitignore, linha 1", "dica: regra, arquivo e linha (\(cellView(se, eTarget)?.toolTip ?? "nil"))")
check(cellLabel(se, eTarget) == "target, pasta, corresponde a uma regra de exclusão", "VoiceOver: \"corresponde a uma regra de exclusão\" no rótulo (\(cellLabel(se, eTarget) ?? "nil"))")
check(cellView(se, eTarget)?.accessibilityHelp() == "Corresponde à regra `target/` em .gitignore, linha 1", "VoiceOver: a regra como ajuda")
check(cellView(se, eKeep)?.toolTip == nil && cellLabel(se, eKeep) == "keep.log, arquivo", "incluído por negação: sem dica nem marca")
// Expandir uma pasta excluída: só os filhos diretos, todos herdando; o .gitignore de dentro não vale.
let appliedBefore7b = te.session.appliedResults
se.outline.expandItem(eTarget)
check(waitUntil { eTarget.listed }, "pasta excluída expande normalmente")
spin(0.2)
let eDebug = child(se, eTarget, "debug")!, eX = child(se, eTarget, "x.txt")!
check(eDebug.exclusion == .excludedInherited && eX.exclusion == .excludedInherited, "os filhos herdam a exclusão (a negação de dentro não traz de volta)")
check(!eDebug.expanded && eDebug.folder == nil && te.session.appliedResults == appliedBefore7b + 1, "nenhuma leitura além dos filhos diretos")
check(cellView(se, eX)?.toolTip == "Dentro de uma pasta que corresponde à regra `target/` em .gitignore, linha 1", "dica do item herdado")
check(dimmed(se, eX), "item herdado esmaecido")
// .git com ⇧⌘.: ocultado pelo Puga, e o que está dentro dele aparece como na parte 1.
se.toggleHiddenItems(nil)
let eGit = child(se, te.root, ".git")!
check(eGit.isPugaHidden && dimmed(se, eGit), ".git visível sob pedido, esmaecido como na parte 1")
se.outline.expandItem(eGit)
check(waitUntil { eGit.listed }, ".git expandido")
let eHead = child(se, eGit, "HEAD")!
check(eHead.exclusion == .none && !dimmed(se, eHead), "dentro de .git: nada de regras nem esmaecimento (como na parte 1)")
se.outline.collapseItem(eGit)
se.toggleHiddenItems(nil)
se.outline.expandItem(eSrc)
check(waitUntil { eSrc.listed }, "src expandida")
let eB = child(se, eSrc, "b.log")!
check(eB.exclusion == .excluded, "regra da raiz vale na subpasta")
snapshot(we, "exclusao")
// Gravar no mesmo .gitignore (FSEvents): reclassifica em cerca de 1 s, sem mudar a ordem.
let ino0 = inode(r2 + "/.gitignore")
let order0 = rowTexts(se)
var t7b = Date()
writeInPlace(r2 + "/.gitignore", "target/\nsrc/\n")
check(inode(r2 + "/.gitignore") == ino0, "gravação no mesmo arquivo (mesmo identificador)")
check(waitUntil(5) { eLog.exclusion == .none && eB.exclusion == .excludedInherited && eSrc.exclusion == .excluded }, "reclassificado: a.log volta, src passa a ser excluída e b.log herda")
measure(String(format: "reclassificação depois de gravar no .gitignore (projeto comum): %.0f ms", Date().timeIntervalSince(t7b) * 1000))
check(!dimmed(se, eLog) && dimmed(se, eSrc) && dimmed(se, eB), "linhas redesenhadas com a cor nova")
check(rowTexts(se) == order0, "a ordem e as linhas não mudam")
check(te.reclassifications > 0, "só reclassificação, sem nova ordenação das linhas")
// Apagar o .gitignore: nada excluído.
try! fm.removeItem(atPath: r2 + "/.gitignore")
check(waitUntil(5) { eTarget.exclusion == .none && eSrc.exclusion == .none && eB.exclusion == .none && eX.exclusion == .none }, "sem .gitignore: nada esmaecido")
we.window?.close()
spin(0.2)

// Pasta ampla (raiz de volume): o .gitignore tem observador próprio, no mesmo orçamento.
let dmg2 = base + "/regras.dmg", mnt2 = base + "/mnt-regras"
try? fm.createDirectory(atPath: mnt2, withIntermediateDirectories: true)
if hdiutil(["create", "-quiet", "-size", "16m", "-fs", "APFS", "-volname", "ORKAE2", dmg2]) && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mnt2, dmg2]) {
    try! fm.createDirectory(atPath: mnt2 + "/p", withIntermediateDirectories: true)
    try! fm.createDirectory(atPath: mnt2 + "/q", withIntermediateDirectories: true)
    for f in ["x.o", "p/y.tmp", "p/z.txt", "q/w.tmp"] { touch(mnt2 + "/" + f) }
    try! "*.o\n".write(toFile: mnt2 + "/.gitignore", atomically: false, encoding: .utf8)
    try! "*.tmp\n".write(toFile: mnt2 + "/p/.gitignore", atomically: false, encoding: .utf8)
    try! "*.tmp\n".write(toFile: mnt2 + "/q/.gitignore", atomically: false, encoding: .utf8)
    let budgetBefore = delegate.projectBudget
    delegate.projectBudget = ProjectDescriptorBudget(capacity: 4)
    let wa = openProject(mnt2)
    let sa = sidebar(wa)
    let ta = wa.project!.tree
    check(ta.isBroad, "raiz de volume: pasta ampla")
    let aX = child(sa, ta.root, "x.o")!, aP = child(sa, ta.root, "p")!, aQ = child(sa, ta.root, "q")!
    check(aX.exclusion == .excluded, "pasta ampla: regras valem nas pastas expandidas")
    check(waitUntil { ta.session.ruleWatchers == 1 } && delegate.projectBudget.inUse == 2, "raiz e o .gitignore dela: 2 do orçamento")
    sa.outline.expandItem(aP)
    check(waitUntil { aP.listed && ta.session.ruleWatchers == 2 && ta.session.kqueueWatchers == 1 }, "pasta com .gitignore: observador da pasta e do arquivo")
    check(delegate.projectBudget.inUse == 4, "orçamento: 4 de 4")
    let aZ = child(sa, aP, "z.txt")!
    // Gravar no mesmo .gitignore de uma pasta ampla: o kqueue da pasta não vê; o do arquivo vê.
    let inoP = inode(mnt2 + "/p/.gitignore")
    t7b = Date()
    writeInPlace(mnt2 + "/p/.gitignore", "z.txt\n")
    check(inode(mnt2 + "/p/.gitignore") == inoP, "gravação no mesmo arquivo")
    check(waitUntil(5) { aZ.exclusion == .excluded && child(sa, aP, "y.tmp")?.exclusion == ProjectExclusion.none }, "pasta ampla: gravação no .gitignore reclassifica sem \"Atualizar\"")
    measure(String(format: "reclassificação depois de gravar no .gitignore (pasta ampla, kqueue do arquivo): %.0f ms", Date().timeIntervalSince(t7b) * 1000))
    writeInPlace(mnt2 + "/.gitignore", "")
    check(waitUntil(5) { aX.exclusion == .none }, "pasta ampla: .gitignore da raiz gravado no mesmo arquivo reclassifica")
    // Sem orçamento para pasta e arquivo: a pasta fica possivelmente desatualizada.
    sa.outline.expandItem(aQ)
    check(waitUntil { aQ.listed }, "terceira pasta")
    check(waitUntil { aQ.status == .possiblyStale }, "sem orçamento para pasta e .gitignore: \"Possivelmente desatualizada\"")
    check(delegate.projectBudget.inUse <= 4, "orçamento respeitado (\(delegate.projectBudget.inUse) de 4)")
    sa.outline.collapseItem(aP)
    check(waitUntil { ta.session.ruleWatchers == 1 } && delegate.projectBudget.inUse == 2, "recolher devolve pasta e arquivo ao orçamento")
    snapshot(wa, "exclusao-ampla")
    wa.window?.close()
    spin(0.2)
    check(delegate.projectBudget.inUse == 0 && ta.isClosed && ta.session.ruleWatchers == 0, "fechar devolve tudo e fecha os observadores dos .gitignore")
    delegate.projectBudget = budgetBefore
    _ = hdiutil(["detach", "-quiet", "-force", mnt2])
} else {
    check(false, "imagem APFS para as regras numa pasta ampla (hdiutil)")
}

// ═════ 8. Desempenho: 10 mil e 100 mil entradas, enxurrada ═════
let perf = base + "/perf"
try! fm.createDirectory(atPath: perf + "/dez", withIntermediateDirectories: true)
try! fm.createDirectory(atPath: perf + "/cem", withIntermediateDirectories: true)
try! fm.createDirectory(atPath: perf + "/enx", withIntermediateDirectories: true)
for i in 0..<10_000 { touch(perf + "/dez/arquivo \(i).txt") }
for i in 0..<100_000 { touch(perf + "/cem/item-\(i).rs") }
let wp = openProject(perf)
let sp = sidebar(wp)
let tp = wp.project!.tree
wp.window?.makeKeyAndOrderFront(nil)
let meter = StallMeter()
for run in 1...3 {
    let dez = child(sp, tp.root, "dez")!
    meter.start()
    t = Date()
    sp.outline.expandItem(dez)
    _ = waitUntil(5) { dez.listed && sp.outline.numberOfRows > 3 }
    wp.window?.displayIfNeeded()
    let firstRows = Date().timeIntervalSince(t)
    let gap = meter.stop()
    let visible = sp.outline.rows(in: sp.outline.visibleRect).length
    check(firstRows < 0.1, String(format: "10 mil entradas (rodada %d): primeiras linhas na tela em %.0f ms (critério 3: < 100 ms)", run, firstRows * 1000))
    measure(String(format: "10 mil: primeiras linhas %.0f ms; maior pausa da thread principal %.1f ms; %d linhas visíveis", firstRows * 1000, gap * 1000, visible))
    sp.outline.collapseItem(dez)
    spin(0.1)
}
let cem = child(sp, tp.root, "cem")!
meter.start()
t = Date()
sp.outline.expandItem(cem)
_ = waitUntil(20) { cem.listed }
wp.window?.displayIfNeeded()
let cemTime = Date().timeIntervalSince(t)
let cemGap = meter.stop()
check(sp.outline.numberOfRows >= 100_000, "100 mil entradas na árvore")
check(cemGap < 0.1, String(format: "100 mil: maior pausa da thread principal %.1f ms (critério 4: < 100 ms)", cemGap * 1000))
measure(String(format: "100 mil: expandir até as linhas na tela %.0f ms; maior pausa %.1f ms; maior aplicação na thread principal %.1f ms", cemTime * 1000, cemGap * 1000, tp.maxApplyDuration * 1000))
let rowViews = sp.outline.subviews.count
check(rowViews < 200, "só as linhas visíveis têm células (\(rowViews) views para 100 mil linhas, RB2)")
// Uma mudança pequena numa pasta enorme: inserção por busca binária, linha a linha.
let incBefore = tp.incrementalUpdates, fullBefore = tp.fullSorts
meter.start()
t = Date()
touch(perf + "/cem/item-50000-novo.rs")
check(waitUntil(5) { cem.children.count == 100_001 }, "100 mil + 1: arquivo novo aparece")
let incTime = Date().timeIntervalSince(t)
let incGap = meter.stop()
check(tp.incrementalUpdates > incBefore && tp.fullSorts == fullBefore, "mudança pequena: inserção por busca binária (sem reordenar tudo)")
let pos = cem.children.firstIndex { $0.displayName == "item-50000-novo.rs" }!
let around = cem.children[(pos - 1)...(pos + 1)].map(\.displayName)
check(around == finderOrder(around.map { ($0, false) }), "inserido na posição da ordem do Finder (\(around))")
measure(String(format: "100 mil + 1: na árvore em %.0f ms; maior pausa %.1f ms; aplicação na thread principal %.1f ms", incTime * 1000, incGap * 1000, tp.lastApplyDuration * 1000))
// Ordem conferida inteira com a comparação do sistema.
let cemNames = cem.children.map(\.displayName)
check(cemNames == finderOrder(cemNames.map { ($0, false) }), "100 mil: ordem igual à da comparação do Finder")
meter.start()
t = Date()
sp.outline.collapseItem(cem)
let colTime = Date().timeIntervalSince(t)
let colGap = meter.stop()
measure(String(format: "100 mil: recolher %.0f ms; maior pausa %.1f ms", colTime * 1000, colGap * 1000))
check(colGap < 0.1, "recolher 100 mil: pausa abaixo de 100 ms")

// Enxurrada: 5 mil arquivos numa pasta expandida, com a árvore na tela.
let enx = child(sp, tp.root, "enx")!
sp.outline.expandItem(enx)
_ = waitUntil { enx.listed }
let appliedBeforeStorm = tp.appliedUpdates
meter.start()
t = Date()
nonisolated(unsafe) var created = 0.0
DispatchQueue.global().async {
    let c0 = Date()
    for i in 0..<5_000 { touch(perf + "/enx/e\(i).txt") } // fora da thread principal (só a árvore é medida)
    created = Date().timeIntervalSince(c0)
}
check(waitUntil(15) { enx.children.count == 5_000 }, "enxurrada: os 5 mil arquivos na árvore")
let stormTime = Date().timeIntervalSince(t)
let stormGap = meter.stop()
let enxRows = (0..<sp.outline.numberOfRows).compactMap { sp.outline.item(atRow: $0) as? ProjectNode }.filter { $0.parent === enx }.count
check(enxRows == 5_000, "linhas da árvore iguais ao disco")
check(stormGap < 0.1, String(format: "enxurrada: maior pausa da thread principal %.1f ms (RB3: < 100 ms)", stormGap * 1000))
measure(String(format: "enxurrada de 5 mil: criados em %.2f s; árvore igual ao disco em %.2f s; %d aplicações na árvore; maior pausa %.1f ms",
               created, stormTime, tp.appliedUpdates - appliedBeforeStorm, stormGap * 1000))
wp.window?.close()
spin(0.2)

// ═════ 9. Fechar projeto: pergunta pelos não salvos; encerra tudo ═════
spin(0.3)
let w4 = openProject(r1)
check(delegate.open(url: URL(fileURLWithPath: r1)) === w4 || delegate.controllers.filter { $0.project != nil }.count == 1,
      "abrir a mesma pasta de novo traz a janela dela, sem segundo projeto")
check(delegate.projects.count == 1, "um projeto aberto")
let t4 = w4.project!.tree
let mainNode = child(sidebar(w4), t4.root, "main.rs")!
let edited = delegate.openFromProject(mainNode, in: w4)!
edited.textView.viewport.insertText("alteração", replacementRange: NSRange(location: NSNotFound, length: 0))
let other = delegate.openFromProject(child(sidebar(w4), t4.root, "b.txt")!, in: w4)!
spin(0.05)
check(edited.hasUnsavedChanges && delegate.controllers.filter { $0.project === w4.project }.count == 2, "duas abas, uma com alterações")
let fileMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Arquivo" }?.submenu
check(fileMenu?.items.contains { $0.title == "Fechar projeto" } == true, "menu Arquivo: \"Fechar projeto\"")
other.closeProject(nil)
check(waitUntil(2) { edited.window?.attachedSheet != nil }, "fechar projeto: pergunta pelo documento não salvo")
edited.window?.endSheet(edited.window!.attachedSheet!, returnCode: .alertThirdButtonReturn) // Cancelar
spin(0.1)
check(delegate.controllers.filter { $0.project === w4.project }.count == 2 && !t4.isClosed, "Cancelar: nada fecha")
other.closeProject(nil)
_ = waitUntil(2) { edited.window?.attachedSheet != nil }
edited.window?.endSheet(edited.window!.attachedSheet!, returnCode: .alertSecondButtonReturn) // Não salvar
check(waitUntil(2) { t4.isClosed && delegate.projects.isEmpty }, "Não salvar: todas as abas fecham e o projeto é encerrado")
check(!delegate.controllers.contains { $0.project != nil }, "nenhuma aba do projeto")

// Depois de fechar: nada mais chega, descritores e orçamento voltam.
for wc in delegate.controllers { wc.window?.close() }
spin(0.5)
check(delegate.projects.isEmpty && delegate.projectBudget.inUse == 0, "todos os projetos encerrados; orçamento em 0")
let fdAfter = openFDs()
check(fdAfter <= fdBaseline + 2, "descritores do processo de volta ao início (\(fdBaseline) → \(fdAfter))")

chmod(r1 + "/fechada", 0o755)
print("\n\(passes) ok, \(failures) falhas")
for line in report { print("MEDIDA \(line)") }
exit(failures == 0 ? 0 : 1)
