// Janela do bloco 1: mostra as informações do documento aberto. O texto ainda não é
// exibido (ADR 0003 exige o RENDERING.md antes); não há edição, cursor nem desfazer.

import AppKit

@MainActor
final class DocumentWindowController: NSWindowController {
    private var editorDocument: EditorDocument?

    private let nameValue = DocumentWindowController.value()
    private let pathValue = DocumentWindowController.value(selectable: true)
    private let sizeValue = DocumentWindowController.value()
    private let linesValue = DocumentWindowController.value()
    private let encodingValue = DocumentWindowController.value()
    private let endingsValue = DocumentWindowController.value()
    private let statusValue = DocumentWindowController.value()
    private let saveButton = NSButton(title: "Salvar", target: nil, action: nil)

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 260),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Orka"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildContent()
        window.center()
        showWindow(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) não é usado")
    }

    var hasDocument: Bool { editorDocument != nil }

    // MARK: Ações

    @objc func openDocument(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.open(url: url) }
        }
    }

    func open(url: URL) {
        do {
            // Uma falha não altera o documento já aberto.
            let doc = try EditorDocument.open(url: url)
            editorDocument = doc
            display(doc.info)
            statusValue.stringValue = "Aberto sem alterações."
        } catch {
            alert("Não foi possível abrir “\(url.lastPathComponent)”.", message(for: error))
        }
    }

    @objc func saveDocument(_ sender: Any?) {
        guard let editorDocument else { return }
        do {
            switch try editorDocument.save() {
            case .complete:
                statusValue.stringValue = "Salvo. Durabilidade completa."
            case .reduced(let note):
                statusValue.stringValue = "Salvo com durabilidade reduzida."
                alert("Salvo com durabilidade reduzida.", note)
            case .noGuarantee(let note):
                statusValue.stringValue = "Gravado, sem garantia de durabilidade."
                alert("Gravado, sem garantia de durabilidade.", note)
            }
            display(editorDocument.info)
        } catch {
            statusValue.stringValue = "Não foi salvo. O arquivo em disco não foi alterado."
            alert("Não foi possível salvar.", message(for: error))
        }
    }

    // MARK: Interface

    private static func value(selectable: Bool = false) -> NSTextField {
        let f = NSTextField(labelWithString: "—")
        f.isSelectable = selectable
        f.lineBreakMode = .byTruncatingMiddle
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }

    private func buildContent() {
        let rows: [(String, NSTextField)] = [
            ("Nome", nameValue), ("Caminho", pathValue), ("Tamanho", sizeValue), ("Linhas", linesValue),
            ("Codificação", encodingValue), ("Fins de linha", endingsValue), ("Situação", statusValue),
        ]
        let grid = NSGridView(views: rows.map { label, value in
            let l = NSTextField(labelWithString: label + ":")
            l.alignment = .right
            l.textColor = .secondaryLabelColor
            return [l, value]
        })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 6
        grid.columnSpacing = 10

        let openButton = NSButton(title: "Abrir…", target: self, action: #selector(openDocument(_:)))
        saveButton.target = self
        saveButton.action = #selector(saveDocument(_:))
        saveButton.isEnabled = false
        let buttons = NSStackView(views: [openButton, saveButton])

        let stack = NSStackView(views: [grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])
        window?.contentView = content
        statusValue.stringValue = "Nenhum arquivo aberto."
    }

    private func display(_ info: DocumentInfo?) {
        guard let info else { return }
        saveButton.isEnabled = true
        window?.title = info.name
        window?.representedURL = URL(fileURLWithPath: info.path)
        nameValue.stringValue = info.name
        pathValue.stringValue = info.path
        sizeValue.stringValue = ByteCountFormatter.string(fromByteCount: Int64(info.sizeBytes), countStyle: .file) + " (\(info.sizeBytes) bytes)"
        linesValue.stringValue = String(info.lines)
        encodingValue.stringValue = info.encoding
        endingsValue.stringValue = info.lineEndings
    }

    private func alert(_ title: String, _ text: String) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.beginSheetModal(for: window)
    }

    private func message(for error: Error) -> String {
        switch error {
        case let e as DocumentOpenError:
            switch e {
            case .notFound: return "O arquivo não existe."
            case .permissionDenied: return "Sem permissão para ler o arquivo."
            case .isDirectory: return "É uma pasta, não um arquivo."
            case .notRegularFile: return "Não é um arquivo comum."
            case .invalidUTF8(let offset): return "O arquivo não é UTF-8 válido (byte \(offset)). O Orka abre só UTF-8 e não converte codificações."
            case .unsupportedEncoding(let enc): return "Codificação \(enc) não suportada. O Orka abre só UTF-8 e não converte codificações."
            case .io(let m): return m
            }
        case let e as DocumentSaveError:
            switch e {
            case .externallyModified(let reason):
                return "O arquivo foi alterado fora do Orka (\(reason)). Para não apagar essa alteração, nada foi gravado."
            case .permissionDenied(let step): return "Sem permissão (etapa: \(step)). O arquivo em disco não foi alterado."
            case .io(let step, let m): return "Falha na etapa de \(step): \(m). O arquivo em disco não foi alterado."
            }
        default:
            return String(describing: error)
        }
    }
}

extension DocumentWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(saveDocument(_:)) ? hasDocument : true
    }
}
