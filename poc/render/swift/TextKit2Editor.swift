// PoC-1, abordagem A — TextKit 2 (NSTextView com NSTextLayoutManager).
//
// Linha de base: o que o AppKit oferece pronto. O documento vive no
// NSTextStorage (fora do núcleo Rust): é a "segunda fonte de verdade" apontada
// na avaliação de viabilidade.
//
// Para comparar de forma justa com o editor Core Text:
// - sem quebra de linha e com altura de linha fixa de 18 pt;
// - o mesmo destaque sintético, aplicado só às linhas visíveis por meio de
//   atributos de renderização (não altera o texto armazenado);
// - correções automáticas, verificação ortográfica e desfazer desligados.

import AppKit

@MainActor
final class TextKit2Editor {
    let scrollView = NSScrollView()
    let textView: NSTextView

    init(text: String) {
        textView = NSTextView(usingTextLayoutManager: true)
        precondition(textView.textLayoutManager != nil, "TextKit 2 não está ativo")

        textView.isRichText = false
        textView.allowsUndo = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.backgroundColor = EditorTheme.background
        textView.insertionPointColor = EditorTheme.caret
        textView.textContainerInset = NSSize(width: EditorTheme.textInset, height: 0)

        // Sem quebra de linha, como o editor Core Text.
        if !Self.wrappingEnabled {
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = EditorTheme.lineHeight
        paragraph.maximumLineHeight = EditorTheme.lineHeight
        let attributes: [NSAttributedString.Key: Any] = [
            .font: EditorTheme.font, .foregroundColor: EditorTheme.foreground, .paragraphStyle: paragraph,
        ]
        textView.typingAttributes = attributes
        textView.defaultParagraphStyle = paragraph
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.documentView = textView
        textView.autoresizingMask = [.width]

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.highlightVisibleText() }
        }
        NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification, object: textView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.highlightVisibleText() }
        }
    }

    /// Aplica o destaque às linhas visíveis. Força o layout do viewport antes,
    /// para que o intervalo visível já reflita a rolagem ou a edição.
    /// `ORKA_TK2_HIGHLIGHT=0` desliga o destaque, para isolar o custo do próprio TextKit 2.
    static let highlightingEnabled = ProcessInfo.processInfo.environment["ORKA_TK2_HIGHLIGHT"] != "0"

    /// `ORKA_TK2_WRAP=1` liga a quebra de linha (configuração padrão do NSTextView).
    static let wrappingEnabled = ProcessInfo.processInfo.environment["ORKA_TK2_WRAP"] == "1"

    func highlightVisibleText() {
        guard Self.highlightingEnabled else { return }
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = layoutManager.textContentManager as? NSTextContentStorage,
              let storage = textView.textStorage else { return }
        layoutManager.textViewportLayoutController.layoutViewport()
        guard let viewport = layoutManager.textViewportLayoutController.viewportRange else { return }
        let documentStart = contentStorage.documentRange.location
        let start = contentStorage.offset(from: documentStart, to: viewport.location)
        let end = contentStorage.offset(from: documentStart, to: viewport.endLocation)
        layoutManager.removeRenderingAttribute(.foregroundColor, for: viewport)

        let string = storage.mutableString
        string.enumerateSubstrings(in: NSRange(location: start, length: end - start), options: [.byLines, .substringNotRequired]) {
            _, lineRange, _, _ in
            SwiftHighlighter.forEachToken(in: string, lineRange: lineRange) { range, style in
                // Relativo ao início do viewport: percorre poucos parágrafos, não o documento.
                guard let location = contentStorage.location(viewport.location, offsetBy: range.location - start),
                      let endLocation = contentStorage.location(location, offsetBy: range.length),
                      let textRange = NSTextRange(location: location, end: endLocation) else { return }
                layoutManager.addRenderingAttribute(.foregroundColor, value: EditorTheme.color(forStyle: style), for: textRange)
            }
        }
    }
}

/// O mesmo tokenizador sintético do núcleo Rust, em Swift, sobre UTF-16.
enum SwiftHighlighter {
    private static let keywords: Set<String> = ["fn", "let", "for", "if", "in", "return", "struct", "impl", "match", "type", "mut"]

    static func forEachToken(in string: NSString, lineRange: NSRange, _ body: (NSRange, UInt8) -> Void) {
        let end = NSMaxRange(lineRange)
        func isDigit(_ c: unichar) -> Bool { c >= 48 && c <= 57 }
        func isWordStart(_ c: unichar) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
        func isWord(_ c: unichar) -> Bool { isWordStart(c) || isDigit(c) }
        var index = lineRange.location
        while index < end {
            let c = string.character(at: index)
            if c == 47, index + 1 < end, string.character(at: index + 1) == 47 {
                body(NSRange(location: index, length: end - index), 3)
                return
            } else if c == 34 {
                var close = index + 1
                while close < end, string.character(at: close) != 34 { close += 1 }
                let tokenEnd = min(close + 1, end)
                body(NSRange(location: index, length: tokenEnd - index), 2)
                index = tokenEnd
            } else if isDigit(c) {
                var tokenEnd = index
                while tokenEnd < end, isDigit(string.character(at: tokenEnd)) { tokenEnd += 1 }
                body(NSRange(location: index, length: tokenEnd - index), 4)
                index = tokenEnd
            } else if isWordStart(c) {
                var tokenEnd = index
                while tokenEnd < end, isWord(string.character(at: tokenEnd)) { tokenEnd += 1 }
                let range = NSRange(location: index, length: tokenEnd - index)
                if keywords.contains(string.substring(with: range)) { body(range, 1) }
                index = tokenEnd
            } else {
                index += 1
            }
        }
    }
}
