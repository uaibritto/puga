// Bloco 8, P0: NSOutlineView com 100 mil linhas (código descartável de medição).
// Barra lateral em estilo de lista lateral (.sourceList), baseada em views (ícone + nome),
// dados reais das pastas de medição. Mede: expandir, primeiro quadro, rolagem, salto,
// recolher, memória e consultas de acessibilidade (AXUIElement, como o VoiceOver).
// Uso: outline <pasta-base>
import AppKit
import ApplicationServices

final class Node: NSObject {
    let name: String
    let isDir: Bool
    var children: [Node] = []
    init(_ name: String, _ isDir: Bool) { self.name = name; self.isDir = isDir }
}

func load(_ path: String, depth: Int) -> [Node] {
    let fm = FileManager.default
    let names = (try! fm.contentsOfDirectory(atPath: path) as NSArray)
        .sortedArray(using: #selector(NSString.localizedStandardCompare(_:))) as! [String]
    return names.map { n in
        var isDir: ObjCBool = false
        fm.fileExists(atPath: path + "/" + n, isDirectory: &isDir)
        let node = Node(n, isDir.boolValue)
        if isDir.boolValue && depth > 0 { node.children = load(path + "/" + n, depth: depth - 1) }
        return node
    }
}

let base = CommandLine.arguments[1]
let flatRoot = Node("flat (100 mil)", true)
flatRoot.children = load(base + "/flat", depth: 0)
let tenK = Node("10 mil", true)
tenK.children = Array(flatRoot.children.prefix(10_000))
let treeRoot = Node("tree (5 mil pastas)", true)
treeRoot.children = load(base + "/tree", depth: 3)
let roots = [tenK, flatRoot, treeRoot]

@MainActor final class DataSource: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let folder = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)!
    let doc = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)!
    var made = 0
    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? roots.count : (item as! Node).children.count
    }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        item == nil ? roots[index] : (item as! Node).children[index]
    }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as! Node).isDir }
    func outlineView(_ o: NSOutlineView, viewFor col: NSTableColumn?, item: Any) -> NSView? {
        let n = item as! Node
        var cell = o.makeView(withIdentifier: .init("c"), owner: nil) as? NSTableCellView
        if cell == nil {
            made += 1
            let c = NSTableCellView()
            c.identifier = .init("c")
            let iv = NSImageView(), tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingMiddle
            iv.translatesAutoresizingMaskIntoConstraints = false
            tf.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(iv); c.addSubview(tf)
            c.imageView = iv; c.textField = tf
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            cell = c
        }
        cell!.textField!.stringValue = n.name
        cell!.imageView!.image = n.isDir ? folder : doc
        return cell
    }
}

func rssMiB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Double(info.phys_footprint) / 1048576
}

@MainActor func ms(_ f: () -> Void) -> Double {
    let t = DispatchTime.now().uptimeNanoseconds
    f()
    return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
}
func pct(_ v: [Double], _ p: Double) -> Double { let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))] }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    app.activate(ignoringOtherApps: true)
    func pump(_ s: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    let ds = DataSource()
    let outline = NSOutlineView()
    outline.style = .sourceList
    outline.headerView = nil
    outline.rowSizeStyle = .default
    let col = NSTableColumn(identifier: .init("n"))
    outline.addTableColumn(col)
    outline.outlineTableColumn = col
    outline.dataSource = ds
    outline.delegate = ds
    outline.setAccessibilityLabel("Arquivos do projeto")
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 280, height: 800))
    scroll.documentView = outline
    scroll.hasVerticalScroller = true
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 280, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.title = "P0 — barra lateral"
    window.contentView = scroll
    window.makeKeyAndOrderFront(nil)
    pump(0.5)
    let rss0 = rssMiB()
    print(String(format: "memória (phys_footprint) com os modelos carregados, sem expandir: %.1f MiB", rss0))

    // Expandir e primeiro quadro.
    for (label, node) in [("10 mil", tenK), ("100 mil", flatRoot)] {
        var tExpand = 0.0, tFrame = 0.0
        tExpand = ms { outline.expandItem(node) }
        tFrame = ms { window.displayIfNeeded() }
        CATransaction.flush()
        print(String(format: "expandir pasta com %@ filhos: expandItem %.2f ms + primeiro quadro %.2f ms = %.2f ms; linhas = %d; células criadas até aqui = %d",
                     label, tExpand, tFrame, tExpand + tFrame, outline.numberOfRows, ds.made))
        pump(0.2)
        let tCollapse = ms { outline.collapseItem(node); window.displayIfNeeded() }
        print(String(format: "recolher (%@): %.2f ms", label, tCollapse))
        pump(0.2)
    }
    outline.expandItem(flatRoot)
    window.displayIfNeeded()
    pump(0.3)
    print(String(format: "memória com 100 mil linhas expandidas: %.1f MiB (+%.1f)", rssMiB(), rssMiB() - rss0))

    // Rolagem: 300 passos de 3 linhas (como a roda do mouse), cada um até o quadro.
    var steps: [Double] = []
    let clip = scroll.contentView
    for i in 0..<300 {
        steps.append(ms {
            clip.scroll(to: NSPoint(x: 0, y: CGFloat(i) * outline.rowHeight * 3 + 2000))
            scroll.reflectScrolledClipView(clip)
            window.displayIfNeeded()
        })
    }
    print(String(format: "rolagem (300 passos de 3 linhas): p50 %.2f ms, p95 %.2f ms, máx %.2f ms; células criadas = %d",
                 pct(steps, 0.5), pct(steps, 0.95), steps.max()!, ds.made))
    var jumps: [Double] = []
    for r in [50_000, 99_000, 10, 75_000, 25_000] {
        jumps.append(ms { outline.scrollRowToVisible(r); window.displayIfNeeded() })
    }
    print(String(format: "saltos (scrollRowToVisible): máx %.2f ms", jumps.max()!))
    let tSel = ms { outline.selectRowIndexes([99_999], byExtendingSelection: false); outline.scrollRowToVisible(99_999); window.displayIfNeeded() }
    print(String(format: "selecionar a última linha e mostrá-la: %.2f ms", tSel))

    // Acessibilidade pelo AXUIElement do próprio processo (o VoiceOver é atendido na mesma thread).
    if AXIsProcessTrusted() {
        let appEl = AXUIElementCreateApplication(getpid())
        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
        }
        func find(_ el: AXUIElement, role: String, depth: Int = 0) -> AXUIElement? {
            if (attr(el, kAXRoleAttribute) as? String) == role { return el }
            guard depth < 8, let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            for k in kids { if let f = find(k, role: role, depth: depth + 1) { return f } }
            return nil
        }
        guard let ol = find(appEl, role: kAXOutlineRole) else { print("FALHA outline não encontrado pela acessibilidade"); exit(1) }
        var rows: [AXUIElement] = []
        let tRows = ms { rows = (attr(ol, kAXRowsAttribute) as? [AXUIElement]) ?? [] }
        print(String(format: "AXRows: %d linhas em %.2f ms", rows.count, tRows))
        var vis: [AXUIElement] = []
        let tVis = ms { vis = (attr(ol, kAXVisibleRowsAttribute) as? [AXUIElement]) ?? [] }
        print(String(format: "AXVisibleRows: %d linhas em %.2f ms", vis.count, tVis))
        var cnt: CFIndex = 0
        let tCount = ms { AXUIElementGetAttributeValueCount(ol, kAXRowsAttribute as CFString, &cnt) }
        print(String(format: "contagem de AXRows (AXUIElementGetAttributeValueCount): %d em %.2f ms", cnt, tCount))
        var part: CFArray?
        let tRange = ms { AXUIElementCopyAttributeValues(ol, kAXRowsAttribute as CFString, 50_000, 30, &part) }
        print(String(format: "AXRows por intervalo (30 linhas a partir da 50.000): %d em %.2f ms", (part as? [AXUIElement])?.count ?? -1, tRange))
        var sel: [AXUIElement] = []
        let tSelAX = ms { sel = (attr(ol, kAXSelectedRowsAttribute) as? [AXUIElement]) ?? [] }
        print(String(format: "AXSelectedRows: %d em %.2f ms", sel.count, tSelAX))
        if let last = sel.first {
            let disc = attr(last, kAXDisclosureLevelAttribute)
            let t = ms { _ = attr(last, kAXChildrenAttribute) }
            print("linha selecionada: nível \(disc ?? "?" as AnyObject), filhos em \(String(format: "%.2f", t)) ms")
        }
        // Expandir uma pasta pela acessibilidade (como o VoiceOver: AXDisclosing).
        outline.collapseItem(flatRoot); window.displayIfNeeded()
        let tAll = ms { outline.expandItem(treeRoot, expandChildren: true); window.displayIfNeeded() }
        print(String(format: "expandir tudo na árvore de 5 mil pastas (%d linhas): %.2f ms", outline.numberOfRows, tAll))
        var rows2: [AXUIElement] = []
        let tRows2 = ms { rows2 = (attr(ol, kAXRowsAttribute) as? [AXUIElement]) ?? [] }
        print(String(format: "AXRows na árvore expandida: %d em %.2f ms", rows2.count, tRows2))
        print(String(format: "memória ao fim: %.1f MiB", rssMiB()))
    } else {
        print("acessibilidade: processo sem permissão; consultas AX não medidas")
    }
    exit(0)
}
