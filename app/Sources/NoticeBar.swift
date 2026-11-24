// Faixa de aviso no topo da janela do documento (bloco 4, D2): texto recuperado após
// falha e arquivo alterado ou apagado fora do Orka. Uma mensagem e até dois botões.

import AppKit

@MainActor
final class NoticeBar: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let stack = NSStackView()
    private var actions: [String: () -> Void] = [:]
    private(set) var buttonTitles: [String] = []

    var message: String { label.stringValue }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        stack.addArrangedSubview(label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Aviso")
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) não é usado")
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.22).cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    /// Mostra `message` com os botões dados (título → ação).
    func show(_ message: String, buttons: [(String, () -> Void)]) {
        label.stringValue = message
        for v in stack.arrangedSubviews where v !== label { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        actions = [:]
        buttonTitles = buttons.map(\.0)
        for (title, action) in buttons {
            let b = NSButton(title: title, target: self, action: #selector(pressed(_:)))
            b.controlSize = .small
            b.bezelStyle = .push
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(b)
            actions[title] = action
        }
        isHidden = false
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    func hide() {
        isHidden = true
        actions = [:]
        buttonTitles = []
    }

    @objc private func pressed(_ sender: NSButton) {
        actions[sender.title]?()
    }

    /// Aciona o botão `title` (testes).
    func press(_ title: String) {
        actions[title]?()
    }
}
