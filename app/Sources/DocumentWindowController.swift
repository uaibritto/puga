// Janela do documento. Bloco 2: o texto aparece somente para leitura, numa superfície
// Core Text própria (RENDERING.md); as informações do bloco 1 viram a barra de estado.
// Sem edição, cursor, seleção nem desfazer (bloco de edição).

import AppKit

@MainActor
final class DocumentWindowController: NSWindowController {
    private var editorDocument: EditorDocument?

    let textView = TextScrollView(frame: .zero)
    private let infoLabel = NSTextField(labelWithString: "Nenhum arquivo aberto.")
    private let statusLabel = NSTextField(labelWithString: "")
    private let saveButton = NSButton(title: "Salvar", target: nil, action: nil)

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Orka"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 240)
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
            textView.show(doc)
            display(doc.info)
            statusLabel.stringValue = "Aberto sem alterações."
        } catch {
            alert("Não foi possível abrir “\(url.lastPathComponent)”.", message(for: error))
        }
    }

    @objc func saveDocument(_ sender: Any?) {
        guard let editorDocument else { return }
        do {
            switch try editorDocument.save() {
            case .complete:
                statusLabel.stringValue = "Salvo. Durabilidade completa."
            case .reduced(let note):
                statusLabel.stringValue = "Salvo com durabilidade reduzida."
                alert("Salvo com durabilidade reduzida.", note)
            case .noGuarantee(let note):
                statusLabel.stringValue = "Gravado, sem garantia de durabilidade."
                alert("Gravado, sem garantia de durabilidade.", note)
            }
            display(editorDocument.info)
        } catch {
            statusLabel.stringValue = "Não foi salvo. O arquivo em disco não foi alterado."
            alert("Não foi possível salvar.", message(for: error))
        }
    }

    // MARK: Interface

    private func buildContent() {
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.textColor = .secondaryLabelColor
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let openButton = NSButton(title: "Abrir…", target: self, action: #selector(openDocument(_:)))
        saveButton.target = self
        saveButton.action = #selector(saveDocument(_:))
        saveButton.isEnabled = false
        for b in [openButton, saveButton] {
            b.controlSize = .small
            b.bezelStyle = .push
        }

        let bar = NSStackView(views: [infoLabel, statusLabel, openButton, saveButton])
        bar.orientation = .horizontal
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        bar.setHuggingPriority(.defaultHigh, for: .vertical)

        let content = NSView()
        for v in [textView, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            textView.topAnchor.constraint(equalTo: content.topAnchor),
            textView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window?.contentView = content
    }

    private func display(_ info: DocumentInfo) {
        saveButton.isEnabled = true
        window?.title = info.name
        window?.representedURL = URL(fileURLWithPath: info.path)
        let size = ByteCountFormatter.string(fromByteCount: Int64(info.sizeBytes), countStyle: .file)
        infoLabel.stringValue = "\(size) (\(info.sizeBytes) bytes) · \(info.lines) linhas · \(info.encoding) · fins de linha: \(info.lineEndings)"
        infoLabel.toolTip = info.path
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
