// Destaque de sintaxe na superfície de texto (bloco 6, S2; ADR 0004).
//
// - Agendamento: cada edição e cada mudança da área visível pedem um destaque (pedido
//   barato na thread principal: cópia O(1) do texto e as edições pendentes). Os pedidos
//   de um mesmo ciclo viram um só. O parse roda numa fila serial de fundo; a thread
//   principal nunca espera por ele.
// - Apresentação: o resultado volta para a thread principal, que o entrega ao núcleo
//   (aceita só o mais novo, deslocado pelas edições feitas depois dele) e redesenha.
//   Até lá, o núcleo mantém os estilos anteriores deslocados a cada edição: o texto não
//   perde a cor nem pisca (R4).
// - Nova tentativa do modo completo (janela por latência): um temporizador manda um
//   pedido depois do tempo ocioso que o núcleo informa; qualquer pedido o reinicia.
// - Cores: tabela fixa categoria → cor, com variantes clara e escura (ADR 0004, §3: a
//   cor pertence ao lado Swift). Não é um tema configurável.

import AppKit

/// Cores padrão das categorias de estilo do núcleo (1…15). Categorias sem cor própria
/// (variável, parâmetro, operador, pontuação) usam a cor do texto. Contraste de pelo
/// menos 4,5:1 sobre o fundo do texto nas duas aparências.
enum SyntaxPalette {
    static let count = 16

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        func rgb(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark]) == nil ? rgb(light) : rgb(dark)
        }
    }

    /// Cor de uma categoria, ou nil (cor do texto).
    static func color(_ style: Int) -> NSColor? {
        switch style {
        case 1: dynamic(0x5D6C79, 0x8A99A6) // comentário
        case 2: dynamic(0x9B2393, 0xFC5FA3) // palavra-chave
        case 3: dynamic(0xC41A16, 0xFC6A5D) // string
        case 4: dynamic(0x9C4A00, 0xFD8F3F) // escape
        case 5: dynamic(0x1C00CF, 0xD0BF69) // número
        case 6: dynamic(0x6C36A9, 0xB281EB) // constante
        case 7: dynamic(0x0B4F79, 0x5DD8FF) // tipo
        case 8: dynamic(0x0F68A0, 0x67B7A4) // função
        case 11: dynamic(0x326D74, 0x41A1C0) // propriedade
        case 14: dynamic(0x643820, 0xBF8555) // atributo
        case 15: dynamic(0x9C4A00, 0xFD8F3F) // rótulo
        default: nil
        }
    }

    /// Cores resolvidas na aparência atual (índice = categoria; 0 e as sem cor = texto).
    static func resolved(text: CGColor) -> [CGColor] {
        (0..<count).map { color($0)?.cgColor ?? text }
    }
}

/// Destaque de um documento: trabalhador do Tree-sitter, fila de fundo, agendamento e
/// temporizador da nova tentativa.
@MainActor
final class SyntaxHighlighting {
    let worker: SyntaxWorker
    private let queue = DispatchQueue(label: "dev.orka.sintaxe", qos: .userInitiated)
    private weak var view: TextViewport?
    private let document: EditorDocument
    private var scheduled = false
    private var retryTimer: Timer?
    /// Muda a cada edição e a cada resultado aceito (os estilos exibidos mudaram).
    private(set) var version = 0
    private(set) var mode: HighlightModeKind?
    private(set) var partial = false
    /// Chamado quando o modo ou o aviso de destaque parcial mudam.
    var onModeChange: (() -> Void)?

    // Instrumentação (testes e medições).
    private(set) var requests = 0
    private(set) var results = 0
    private(set) var accepted = 0
    private(set) var retries = 0
    /// Tempo, na thread principal, de aceitar o último resultado (até pedir o desenho).
    private(set) var lastAcceptCost: CFTimeInterval = 0
    /// Chamado depois de cada resultado aceito ou recusado (testes).
    var onResult: ((SyntaxOutcome, Bool) -> Void)?
    /// Pedidos ainda sem resultado.
    private(set) var pending = 0
    /// Nada agendado nem em andamento (testes).
    var isIdle: Bool { !scheduled && pending == 0 }
    /// Temporizador da nova tentativa armado (testes).
    var retryArmed: Bool { retryTimer?.isValid ?? false }

    init(worker: SyntaxWorker, document: EditorDocument, view: TextViewport) {
        self.worker = worker
        self.document = document
        self.view = view
        mode = document.highlightMode
    }

    /// O texto mudou: os estilos exibidos já foram deslocados no núcleo.
    func edited() {
        version += 1
        schedule()
    }

    /// Pede um destaque no próximo ciclo (vários pedidos no mesmo ciclo viram um só).
    func schedule() {
        retryTimer?.invalidate()
        retryTimer = nil
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.sendRequest() }
        }
    }

    private func sendRequest(symbols: Bool = false) {
        if !symbols { scheduled = false }
        guard let view, view.document === document, let (viewport, range) = view.syntaxRanges(),
              let job = symbols ? document.symbolsRequest(viewport: viewport, range: range) : document.syntaxRequest(viewport: viewport, range: range) else { return }
        requests += 1
        pending += 1
        let worker = self.worker
        queue.async { [weak self] in
            let outcome = worker.process(job: job)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(outcome) }
            }
        }
    }

    private func received(_ outcome: SyntaxOutcome?) {
        pending -= 1
        guard let outcome, let view, view.document === document, view.syntax === self else { return }
        results += 1
        let start = CACurrentMediaTime()
        let changed = document.acceptSyntax(outcome)
        if changed {
            accepted += 1
            version += 1
            view.needsDisplay = true
        }
        let newMode = document.highlightMode, newPartial = document.highlightPartial
        if newMode != mode || newPartial != partial {
            mode = newMode
            partial = newPartial
            onModeChange?()
        }
        lastAcceptCost = CACurrentMediaTime() - start
        // Janela por latência: nova tentativa do modo completo depois do tempo ocioso
        // (qualquer pedido novo, por edição ou rolagem, reinicia a contagem).
        if let ms = outcome.retryAfterMillis(), pending == 0, !scheduled {
            retryTimer?.invalidate()
            retryTimer = Timer.scheduledTimer(withTimeInterval: Double(ms) / 1000 + 0.02, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.retries += 1
                    self.schedule()
                }
            }
        }
        onResult?(outcome, changed)
        if outcome.symbolsRequested() { receivedSymbols(outcome) }
    }

    // MARK: Símbolos do documento (bloco 7)

    /// Resposta a um pedido de símbolos.
    enum SymbolsAnswer: Equatable {
        /// Símbolos na revisão atual do documento.
        case symbols([DocumentSymbol])
        /// Fora do modo completo: a lista seria parcial e não é mostrada.
        case unavailable(String)
    }

    private var symbolsWaiting: ((SymbolsAnswer) -> Void)?
    private var symbolsAttempts = 0
    /// Tempo, em segundos, do pedido até a resposta (instrumentação).
    private(set) var lastSymbolsLatency: CFTimeInterval = 0
    private var symbolsStart: CFTimeInterval = 0

    /// Pede os símbolos do documento; `done` é chamado na thread principal com a lista
    /// na revisão atual. Um pedido em andamento é substituído pelo novo.
    func requestSymbols(_ done: @escaping (SymbolsAnswer) -> Void) {
        symbolsWaiting = done
        symbolsAttempts = 0
        symbolsStart = CACurrentMediaTime()
        sendRequest(symbols: true)
    }

    private func receivedSymbols(_ outcome: SyntaxOutcome) {
        guard let done = symbolsWaiting else { return }
        guard let list = outcome.documentSymbols else {
            symbolsWaiting = nil
            done(.unavailable(Self.unavailableReason(outcome.mode())))
            return
        }
        // O texto mudou depois do pedido (teclas enquanto a lista era preparada): as
        // posições seriam de outra revisão. Pede de novo, poucas vezes.
        if Int(outcome.revision()) != document.revision {
            symbolsAttempts += 1
            if symbolsAttempts < 4 {
                sendRequest(symbols: true)
            } else {
                symbolsWaiting = nil
                done(.unavailable("O texto mudou enquanto a lista era preparada. Tente de novo."))
            }
            return
        }
        symbolsWaiting = nil
        lastSymbolsLatency = CACurrentMediaTime() - symbolsStart
        done(.symbols(list))
    }

    private static func unavailableReason(_ mode: HighlightModeKind) -> String {
        switch mode {
        case .windowTooLarge: "Lista de símbolos indisponível: arquivo grande demais para análise completa."
        case .windowSlow: "Lista de símbolos indisponível agora: a análise completa está lenta. Tente de novo em instantes."
        case .offTooLarge: "Lista de símbolos indisponível: arquivo grande demais para análise."
        case .offUnrecognized: "Lista de símbolos indisponível: o texto não foi reconhecido como Rust."
        case .complete: "Lista de símbolos indisponível."
        }
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
    }

    /// Texto curto para a barra de estado quando o destaque está degradado (ADR 0004,
    /// §3: a renderização avisa); nil quando está completo ou não há destaque.
    var degradedNotice: String? {
        if partial { return "Destaque parcial: linhas visíveis longas demais." }
        switch mode {
        case .windowTooLarge: return "Destaque só em volta da área visível (arquivo grande)."
        case .windowSlow: return "Destaque só em volta da área visível (análise lenta; nova tentativa em breve)."
        case .offTooLarge: return "Destaque desligado: arquivo grande demais."
        case .offUnrecognized: return "Destaque desligado: o texto não foi reconhecido como Rust."
        default: return nil
        }
    }
}

extension TextViewport {
    /// Liga (ou desliga) o destaque conforme o nome do arquivo.
    func configureSyntax(fileName: String) {
        guard let doc = document else { return }
        syntax?.stop()
        if let worker = doc.enableSyntax(fileName: fileName) {
            syntax = SyntaxHighlighting(worker: worker, document: doc, view: self)
            syntax?.schedule()
        } else {
            syntax = nil
        }
        styleCache.removeAll()
        segmentStyleCache.removeAll()
        needsDisplay = true
    }

    /// Trecho visível (bytes) e trecho a destacar, para o próximo pedido. O visível é do
    /// primeiro ao último byte na tela: numa linha longa, só os segmentos visíveis (R1).
    /// O trecho destacado tem uma tela de folga acima e abaixo, limitado a 256 KiB de
    /// cada lado do visível.
    func syntaxRanges() -> (Range<Int>, Range<Int>)? {
        guard let doc = document, doc.lineCount > 0 else { return nil }
        let lh = lineHeight
        let first = max(0, min(doc.lineCount - 1, Int(floor(frame.minY / lh))))
        let count = Int(ceil(bounds.height / lh)) + 1
        let last = min(doc.lineCount - 1, first + count - 1)
        let len = doc.byteLength
        func start(_ l: Int) -> Int { l >= doc.lineCount ? len : doc.lineStartByte(l) }
        var vs = start(first), ve = last + 1 < doc.lineCount ? start(last + 1) : len
        if let r = visibleSegmentBytes(first) { vs = r.lowerBound }
        if let r = visibleSegmentBytes(last) { ve = r.upperBound }
        ve = max(vs, ve)
        let margin = 256 << 10
        let rs = max(start(max(0, first - count)), vs - margin)
        let re = min(last + 1 + count < doc.lineCount ? start(last + 1 + count) : len, ve + margin)
        return (vs..<ve, min(rs, vs)..<max(re, ve))
    }

    /// Bytes (no documento) dos segmentos visíveis de uma linha segmentada (R1).
    private func visibleSegmentBytes(_ line: Int) -> Range<Int>? {
        guard let doc = document, let s = segmented[line], !s.entries.isEmpty else { return nil }
        let vL = frame.minX - textInset, vR = vL + max(1, bounds.width - gutterWidth)
        let shown = s.entries.filter { $0.x + $0.width >= vL - Self.tileWidth && $0.x <= vR + Self.tileWidth }
        guard let a = shown.first, let b = shown.last else { return nil }
        let ls = doc.lineStartByte(line)
        return (ls + a.start)..<(ls + b.start + b.bytes)
    }

    /// Estilos de uma linha visível inteira (vazio sem destaque).
    func lineStyles(_ vl: VisibleLine) -> StyleRuns {
        syntax == nil ? [] : styles(forLine: vl.index)
    }

    /// Os estilos exibidos mudaram (edição ou resultado aceito): esquece o cache.
    private func checkStyleVersion(_ syntax: SyntaxHighlighting) {
        guard styleCacheVersion != syntax.version else { return }
        styleCache.removeAll()
        segmentStyleCache.removeAll()
        styleCacheVersion = syntax.version
    }

    /// Estilos de uma linha inteira (até o limite de segmentação), em cache por versão.
    func styles(forLine line: Int) -> StyleRuns {
        guard let syntax, let doc = document else { return [] }
        checkStyleVersion(syntax)
        if let s = styleCache[line] { return s }
        // Uma consulta para as linhas visíveis que faltam.
        let lh = lineHeight
        let first = max(0, Int(floor(frame.minY / lh)))
        let count = Int(ceil(bounds.height / lh)) + 1
        let range = (line >= first && line < first + count) ? first..<(first + count) : line..<(line + 1)
        let got = doc.syntaxLines(first: range.lowerBound, count: range.count, maxBytes: 4 * Self.segmentThreshold)
        for l in range where styleCache[l] == nil { styleCache[l] = got[l] ?? [] }
        return styleCache[line] ?? []
    }

    /// Estilos de um segmento de linha longa (`start` e `bytes` na linha).
    func styles(forSegment line: Int, start: Int, bytes: Int) -> StyleRuns {
        guard let syntax, let doc = document else { return [] }
        checkStyleVersion(syntax)
        let key = SegmentStyleKey(line: line, start: start, bytes: bytes)
        if let s = segmentStyleCache[key] { return s }
        let s = doc.syntaxRuns(line: line, from: start, to: start + bytes)
        segmentStyleCache[key] = s
        return s
    }
}

struct SegmentStyleKey: Hashable {
    let line: Int
    let start: Int
    let bytes: Int
}
