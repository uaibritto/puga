// Camada fina de integração com o núcleo Rust (ADR 0002).
//
// É o único arquivo que conhece os tipos gerados pelo UniFFI (`CoreDocument`,
// `OpenFailure`, `SaveFailure`, ...). O resto do app usa os tipos Swift abaixo, para que
// uma troca de mecanismo na fronteira fique localizada aqui.

import Foundation

/// Informações de um documento aberto, para exibição.
struct DocumentInfo: Equatable {
    let name: String
    let path: String
    let sizeBytes: UInt64
    let lines: UInt64
    let encoding: String
    let lineEndings: String
}

/// Durabilidade alcançada por um salvamento bem-sucedido.
enum SaveDurability: Equatable {
    case complete
    case reduced(note: String)
    case noGuarantee(note: String)
}

enum DocumentOpenError: Error, Equatable {
    case notFound
    case permissionDenied
    case isDirectory
    case notRegularFile
    case invalidUTF8(offset: UInt64)
    case unsupportedEncoding(String)
    case io(String)
}

enum DocumentSaveError: Error, Equatable {
    /// Documento novo, ainda sem arquivo: só "Salvar como…" (bloco 4, D1).
    case untitled
    case externallyModified(reason: String)
    case permissionDenied(step: String)
    case io(step: String, message: String)
}

/// Documento aberto no núcleo. Não guarda cópia do texto: o núcleo é a única fonte.
final class EditorDocument {
    fileprivate let core: CoreDocument

    private init(core: CoreDocument) {
        self.core = core
    }

    fileprivate convenience init(coreDocument: CoreDocument) {
        self.init(core: coreDocument)
    }

    /// Abre o arquivo sem modificá-lo.
    static func open(url: URL) throws(DocumentOpenError) -> EditorDocument {
        do {
            return EditorDocument(core: try CoreDocument.open(path: url.path))
        } catch let e as OpenFailure {
            throw DocumentOpenError(e)
        } catch {
            throw .io(String(describing: error))
        }
    }

    /// Documento novo e vazio, sem arquivo (bloco 4, D1).
    static func newUntitled() -> EditorDocument {
        EditorDocument(core: CoreDocument.newUntitled())
    }

    /// Ainda sem arquivo (salvar exige "Salvar como…")?
    var isUntitled: Bool { core.isUntitled() }

    var info: DocumentInfo {
        let s = core.summary()
        return DocumentInfo(
            name: s.name,
            path: s.path,
            sizeBytes: s.sizeBytes,
            lines: s.lines,
            encoding: s.encoding == .utf8WithBom ? "UTF-8 com BOM" : "UTF-8",
            lineEndings: Self.label(s.lineEndings)
        )
    }

    /// Salva no arquivo de origem.
    func save() throws(DocumentSaveError) -> SaveDurability {
        do {
            let outcome = try core.save()
            switch outcome.durability {
            case .complete: return .complete
            case .reduced: return .reduced(note: outcome.note ?? "")
            case .noGuarantee: return .noGuarantee(note: outcome.note ?? "")
            }
        } catch let e as SaveFailure {
            throw DocumentSaveError(e)
        } catch {
            throw .io(step: "desconhecida", message: String(describing: error))
        }
    }

    private static func label(_ kind: LineEndingKind) -> String {
        switch kind {
        case .none: "nenhum"
        case .lf: "LF"
        case .crlf: "CRLF"
        case .mixed: "misto"
        }
    }
}

private func stepLabel(_ step: SaveStep) -> String {
    switch step {
    case .verify: "verificação"
    case .createTemp: "criação do temporário"
    case .write: "gravação"
    case .metadata: "metadados"
    case .sync: "sincronização"
    case .rename: "substituição"
    }
}

extension DocumentOpenError {
    fileprivate init(_ e: OpenFailure) {
        switch e {
        case .NotFound: self = .notFound
        case .PermissionDenied: self = .permissionDenied
        case .IsDirectory: self = .isDirectory
        case .NotRegularFile: self = .notRegularFile
        case .InvalidUtf8(let offset): self = .invalidUTF8(offset: offset)
        case .UnsupportedEncoding(let encoding): self = .unsupportedEncoding(encoding)
        case .Io(let message): self = .io(message)
        }
    }
}

extension DocumentSaveError {
    fileprivate init(_ e: SaveFailure) {
        switch e {
        case .Untitled: self = .untitled
        case .ExternallyModified(let reason): self = .externallyModified(reason: reason)
        case .PermissionDenied(let step): self = .permissionDenied(step: stepLabel(step))
        case .Io(let step, let message): self = .io(step: stepLabel(step), message: message)
        }
    }
}

// MARK: - Leitura por viewport (bloco 2, RENDERING.md §2)

/// Uma linha visível. `text` termina sempre numa fronteira de `Character`.
struct VisibleLine: Equatable {
    let index: Int
    /// Offset de byte do início da linha no documento (sem o BOM).
    let startByte: Int
    let text: String
    /// Bytes da linha cobertos por `text` (a partir do início da linha).
    let coveredBytes: Int
    let byteLength: Int
    let utf16Length: Int
    /// `text` é a linha inteira.
    var isComplete: Bool { coveredBytes == byteLength }
}

/// Um segmento de linha longa: bytes `start..<start+text.utf8.count`.
struct LineSegment: Equatable {
    let start: Int
    let text: String
    /// Início do próximo segmento, ou `nil` no fim da linha.
    let next: Int?
    /// Fim (exclusivo, bytes na linha) do trecho lido para decidir o corte: o segmento
    /// só depende dos bytes antes daqui. `Int.max` no último segmento.
    var window: Int = .max
}

extension EditorDocument {
    var lineCount: Int { Int(core.displayLineCount()) }

    /// Linhas `first..<first+count`. Uma linha truncada pelo limite perde o último
    /// `Character` (que pode estar incompleto): o texto entregue termina sempre numa
    /// fronteira de `Character`, e `coveredBytes` diz onde continuar.
    func visibleLines(first: Int, count: Int, maxBytesPerLine: Int = 16 * 1024) -> [VisibleLine] {
        guard count > 0, let v = try? core.viewport(first: UInt64(first), count: UInt32(count), maxBytesPerLine: UInt32(maxBytesPerLine)) else { return [] }
        let fields = Int(viewportLineFields())
        return (0..<(v.lines.count / fields)).map { i in
            let m = v.lines[(i * fields)..<((i + 1) * fields)].map(Int.init)
            var text = String(decoding: v.text[m[0]..<(m[0] + m[1])], as: UTF8.self)
            if m[4] == 1 { text = String(text.dropLast()) }
            return VisibleLine(index: Int(v.firstLine) + i, startByte: m[5], text: text, coveredBytes: text.utf8.count, byteLength: m[2], utf16Length: m[3])
        }
    }

    /// Segmento da linha `line` a partir do byte `start`, com até ~`maxBytes` bytes.
    /// Continuação Unicode: num trecho truncado, descarta o último `Character` e, se
    /// `preferBreak`, corta no último espaço ou pontuação dentro dos 256 caracteres
    /// finais. Nada é perdido nem duplicado: o próximo segmento começa em `next`.
    func segment(line: Int, start: Int, maxBytes: Int = 4096, preferBreak: Bool = true) -> LineSegment? {
        var limit = maxBytes
        while true {
            guard let s = try? core.lineSlice(line: UInt64(line), start: UInt64(start), maxBytes: UInt32(limit)) else { return nil }
            let text = String(decoding: s.text, as: UTF8.self)
            if !s.truncated {
                return LineSegment(start: start, text: text, next: nil, window: .max)
            }
            var kept = Substring(text.dropLast())
            if kept.isEmpty {
                limit *= 2 // nem um Character completo coube: pede mais
                continue
            }
            if preferBreak, let cut = kept.suffix(256).lastIndex(where: { $0.isWhitespace || $0.isPunctuation }) {
                kept = kept[...cut] // termina no espaço/pontuação, inclusive
            }
            let segmentText = String(kept)
            return LineSegment(start: start, text: segmentText, next: start + segmentText.utf8.count, window: start + limit)
        }
    }

    // MARK: Índices UTF-16 (acessibilidade básica)

    var utf16Length: Int { Int(core.utf16Length()) }

    func lineUTF16Start(_ line: Int) -> Int? {
        (try? core.lineUtf16Start(line: UInt64(line))).map(Int.init)
    }

    func line(forUTF16 index: Int) -> Int {
        Int(core.lineOfUtf16(index: UInt64(max(0, index))))
    }

    /// Texto exato da linha inteira (até `cap` bytes), juntando segmentos.
    func fullLineText(_ line: Int, cap: Int = 1 << 20) -> String {
        var out = ""
        var start = 0
        while out.utf8.count < cap, let s = segment(line: line, start: start, maxBytes: 64 * 1024, preferBreak: false) {
            out += s.text
            guard let next = s.next else { break }
            start = next
        }
        return out
    }

    /// Texto do documento no intervalo UTF-16 `range`, com os terminadores originais
    /// (`\n` ou `\r\n`, deduzidos dos inícios das linhas). Lido linha a linha.
    func text(utf16Range range: NSRange) -> String {
        guard range.length > 0, range.location < utf16Length else { return "" }
        let end = min(range.location + range.length, utf16Length)
        let first = line(forUTF16: range.location), last = line(forUTF16: max(range.location, end - 1))
        var buffer = ""
        guard let base = lineUTF16Start(first) else { return "" }
        for l in first...last {
            buffer += fullLineText(l)
            guard let s = lineUTF16Start(l), let next = lineUTF16Start(l + 1) else { continue }
            let lineLen = visibleLines(first: l, count: 1, maxBytesPerLine: 0).first?.utf16Length ?? 0
            switch next - (s + lineLen) {
            case 2: buffer += "\r\n"
            case 1: buffer += "\n"
            default: break
            }
        }
        let ns = buffer as NSString
        let local = NSRange(location: range.location - base, length: end - range.location)
        guard local.location >= 0, local.location + local.length <= ns.length else { return "" }
        return ns.substring(with: local)
    }
}


// MARK: - Edição (bloco 3, E3)

/// Seleção em offsets de byte (âncora e cabeça; a âncora pode vir depois).
struct TextSelection: Equatable {
    var anchor: Int
    var head: Int
    var range: Range<Int> { min(anchor, head)..<max(anchor, head) }
    var isEmpty: Bool { anchor == head }
    static func caret(_ at: Int) -> TextSelection { TextSelection(anchor: at, head: at) }
}

/// O que uma edição mudou (para invalidar só o necessário).
struct EditChange: Equatable {
    let firstLine: Int
    let lineCountChanged: Bool
    /// Byte do documento onde a alteração começa (E5: invalidação parcial da linha).
    var start: Int = 0
    /// Quebras de linha removidas e inseridas (as linhas depois do trecho mudam de
    /// número pela diferença).
    var removedLineBreaks = 0
    var insertedLineBreaks = 0
    /// Última linha com texto novo (`firstLine` + quebras inseridas).
    var lastLine: Int { firstLine + insertedLineBreaks }

    init(firstLine: Int, lineCountChanged: Bool, start: Int = 0, removedLineBreaks: Int = 0, insertedLineBreaks: Int = 0) {
        self.firstLine = firstLine
        self.lineCountChanged = lineCountChanged
        self.start = start
        self.removedLineBreaks = removedLineBreaks
        self.insertedLineBreaks = insertedLineBreaks
    }

    init(_ r: EditOutcome) {
        self.init(firstLine: Int(r.firstLine), lineCountChanged: r.removedLineBreaks != r.insertedLineBreaks, start: Int(r.start),
                  removedLineBreaks: Int(r.removedLineBreaks), insertedLineBreaks: Int(r.insertedLineBreaks))
    }
}

extension EditorDocument {
    var selection: TextSelection {
        let s = core.selection()
        return TextSelection(anchor: Int(s.anchor), head: Int(s.head))
    }

    /// Define a seleção (offsets já em limites de `Character`, calculados pela navegação).
    func setSelection(_ s: TextSelection) {
        try? core.setSelection(anchor: UInt64(s.anchor), head: UInt64(s.head))
    }

    @discardableResult
    func replaceSelection(with text: String) -> EditChange? {
        guard let r = try? core.replaceSelection(text: text) else { return nil }
        return EditChange(r)
    }

    var isModified: Bool { core.isModified() }
    /// Tamanho do texto em bytes (sem o BOM).
    var byteLength: Int { (try? core.byteOfUtf16(index: UInt64(utf16Length), rounding: .down)).map(Int.init) ?? 0 }

    func utf16(ofByte b: Int) -> Int { Int(core.utf16OfByte(byte: UInt64(max(0, b)))) }
    func byte(ofUTF16 u: Int) -> Int { (try? core.byteOfUtf16(index: UInt64(max(0, min(u, utf16Length))), rounding: .down)).map(Int.init) ?? 0 }

    /// Linha que contém o byte `b`.
    func line(ofByte b: Int) -> Int { line(forUTF16: utf16(ofByte: b)) }

    /// Byte do início da linha (sem o BOM).
    func lineStartByte(_ line: Int) -> Int {
        visibleLines(first: line, count: 1, maxBytesPerLine: 0).first?.startByte ?? byteLength
    }

    /// Bytes do conteúdo da linha (sem o terminador).
    func lineContentLength(_ line: Int) -> Int {
        visibleLines(first: line, count: 1, maxBytesPerLine: 0).first?.byteLength ?? 0
    }

    /// Texto exato no intervalo de bytes (para copiar).
    func text(byteRange r: Range<Int>) -> String {
        text(utf16Range: NSRange(location: utf16(ofByte: r.lowerBound), length: utf16(ofByte: r.upperBound) - utf16(ofByte: r.lowerBound)))
    }

    /// "Salvar como…".
    func saveAs(url: URL) throws(DocumentSaveError) -> SaveDurability {
        do {
            let outcome = try core.saveAs(path: url.path)
            switch outcome.durability {
            case .complete: return .complete
            case .reduced: return .reduced(note: outcome.note ?? "")
            case .noGuarantee: return .noGuarantee(note: outcome.note ?? "")
            }
        } catch let e as SaveFailure {
            throw DocumentSaveError(e)
        } catch {
            throw .io(step: "desconhecida", message: String(describing: error))
        }
    }

    /// Fim de linha do documento para Enter: CRLF se o documento usa só CRLF.
    var newline: String { info.lineEndings == "CRLF" ? "\r\n" : "\n" }
}

extension EditorDocument {
    /// Bytes exatos do documento (BOM incluído), como seriam gravados.
    var contents: Data { core.contents() }
}


// MARK: - Desfazer e refazer (bloco 3, E4)

extension EditorDocument {
    var canUndo: Bool { core.canUndo() }
    var canRedo: Bool { core.canRedo() }
    func beginUndoGroup() { core.beginUndoGroup() }
    func endUndoGroup() { core.endUndoGroup() }

    /// Desfaz a última unidade; devolve o que mudou, ou `nil` se não havia o que desfazer.
    func undo() -> [EditChange]? {
        core.undo()?.map(EditChange.init)
    }

    func redo() -> [EditChange]? {
        core.redo()?.map(EditChange.init)
    }
}


// MARK: - Recuperação após falha e alteração externa (bloco 4, D2)

/// Situação do arquivo em disco em relação ao que o Puga abriu ou salvou por último.
enum DiskState: Equatable {
    case unchanged
    case modified(reason: String)
    case missing
    case unreadable(String)
}

enum RecoveryError: Error, Equatable {
    /// Pasta ou caminho inseguro: nada gravado nem lido.
    case unsafe(String)
    /// Cópia danificada ou incompleta: não é recuperada.
    case corrupt(String)
    /// Disco cheio: a cópia anterior continua intacta.
    case noSpace
    case io(String)

    fileprivate init(_ e: RecoveryFailure) {
        switch e {
        case .Unsafe(let reason): self = .unsafe(reason)
        case .Corrupt(let reason): self = .corrupt(reason)
        case .NoSpace: self = .noSpace
        case .Io(let message): self = .io(message)
        }
    }

    fileprivate static func wrap(_ error: Error) -> RecoveryError {
        (error as? RecoveryFailure).map(RecoveryError.init) ?? .io(String(describing: error))
    }
}

/// Cópia instantânea de um documento, gravável em outra thread.
struct RecoverySnapshotHandle: Sendable {
    fileprivate let copy: RecoveryCopy

    func write(directory: URL, id: String, label: String) throws(RecoveryError) {
        do { try copy.write(dir: directory.path, id: id, label: label) } catch { throw RecoveryError.wrap(error) }
    }
}

/// Documento lido de uma cópia de recuperação.
struct RecoveredDocument {
    let document: EditorDocument
    let id: String
    let label: String
    let isUntitled: Bool
    let path: String
    let created: Date
    /// O arquivo em disco mudou depois da cópia: salvar pede outro arquivo.
    let originalChanged: Bool
}

enum RecoveryFiles {
    static var fileExtension: String { recoveryFileExtension() }

    /// Cria e confere a pasta (do usuário, 0700, sem link simbólico).
    static func prepare(_ directory: URL) throws(RecoveryError) {
        do { try prepareRecoveryDirectory(dir: directory.path) } catch { throw RecoveryError.wrap(error) }
    }

    /// Temporário de uma gravação interrompida.
    static func isTemporary(_ name: String) -> Bool { isRecoveryTempName(name: name) }

    /// Lê e valida uma cópia.
    static func read(_ url: URL) throws(RecoveryError) -> RecoveredDocument {
        do {
            let r = try readRecoveryFile(path: url.path)
            return RecoveredDocument(document: EditorDocument(coreDocument: r.document), id: r.id, label: r.label, isUntitled: r.untitled, path: r.path,
                                     created: Date(timeIntervalSince1970: TimeInterval(r.createdUnixMs) / 1000), originalChanged: r.originalChanged)
        } catch {
            throw RecoveryError.wrap(error)
        }
    }
}

extension EditorDocument {
    /// Cópia instantânea para a recuperação (barata; gravar é caro).
    func recoverySnapshot() -> RecoverySnapshotHandle { RecoverySnapshotHandle(copy: core.recoveryCopy()) }

    /// O arquivo em disco mudou fora do Puga? Só lê.
    var diskState: DiskState {
        switch core.diskStatus() {
        case .unchanged: .unchanged
        case .modified(let reason): .modified(reason: reason)
        case .missing: .missing
        case .unreadable(let message): .unreadable(message)
        }
    }

    /// "Manter minha versão": a versão atual do disco passa a ser a conhecida; o texto
    /// continua o do editor, não salvo. Nada é gravado.
    func adoptDiskVersion() throws(DocumentOpenError) {
        do {
            try core.adoptDiskVersion()
        } catch let e as OpenFailure {
            throw DocumentOpenError(e)
        } catch {
            throw .io(String(describing: error))
        }
    }
}


// MARK: - Busca e substituição (bloco 4, D3)

/// O que procurar (busca literal, sem expressões regulares).
struct SearchOptions: Equatable, Sendable {
    var text = ""
    var caseSensitive = false
    var wholeWord = false

    fileprivate var data: SearchQueryData { SearchQueryData(needle: text, caseSensitive: caseSensitive, wholeWord: wholeWord) }
}

/// Ocorrências numa revisão do documento: `ranges` em pares início/fim (bytes).
struct SearchHits: Equatable, Sendable {
    let revision: Int
    let total: Int
    let ranges: [Int]
    var count: Int { ranges.count / 2 }
    /// Todas as ocorrências estão em `ranges`?
    var isComplete: Bool { count == total }
    func range(_ i: Int) -> Range<Int> { ranges[2 * i]..<ranges[2 * i + 1] }
}

/// Cópia instantânea do texto para buscar em outra thread.
struct SearchSnapshotHandle: Sendable {
    fileprivate let copy: SearchCopy
    var revision: Int { Int(copy.revision()) }

    /// Todas as ocorrências (até `limit` guardadas); nil se cancelada ou vazia.
    func findAll(_ options: SearchOptions, limit: Int) -> SearchHits? {
        guard let r = try? copy.findAll(query: options.data, limit: UInt64(limit)) else { return nil }
        // Pares de u64 little-endian, copiados de uma vez (arm64 é little-endian).
        let ranges = r.ranges.withUnsafeBytes { raw in Array(raw.bindMemory(to: UInt64.self)).map { Int(UInt64(littleEndian: $0)) } }
        return SearchHits(revision: Int(r.revision), total: Int(r.total), ranges: ranges)
    }

    func findNext(_ options: SearchOptions, from: Int, backwards: Bool, wrap: Bool = true) -> Range<Int>? {
        guard let r = try? copy.findNext(query: options.data, from: UInt64(max(0, from)), backwards: backwards, wrap: wrap) else { return nil }
        return Int(r.start)..<Int(r.end)
    }

    func cancel() { copy.cancel() }
}

extension EditorDocument {
    /// Revisão (muda a cada alteração, inclusive desfazer e refazer).
    var revision: Int { Int(core.revision()) }

    func searchSnapshot() -> SearchSnapshotHandle { SearchSnapshotHandle(copy: core.searchCopy()) }

    /// Substitui as ocorrências (pares início/fim da revisão `revision`) por `text`, numa
    /// única unidade de desfazer. Devolve quantas e a primeira linha alterada, ou nil se
    /// o documento mudou depois da busca (nada é alterado).
    func replace(ranges: [Int], with text: String, revision: Int) -> (count: Int, change: EditChange?)? {
        var packed = Data(count: ranges.count * 8)
        packed.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for (i, v) in ranges.enumerated() { words[i] = UInt64(v).littleEndian }
        }
        guard let r = try? core.replaceRanges(ranges: packed, text: text, expectedRevision: UInt64(revision)) else { return nil }
        return (Int(r.count), r.edit.map(EditChange.init))
    }
}


// MARK: - Indentação (bloco 4, D4)

/// Estilo de indentação: um tab, ou `width` espaços por nível.
struct IndentStyle: Equatable {
    var useTabs: Bool
    var width: Int
}

extension EditorDocument {
    /// Estilo do arquivo, pela amostra das primeiras linhas.
    func detectIndentation() -> IndentStyle {
        let i = core.detectIndentation()
        return IndentStyle(useTabs: i.useTabs, width: Int(i.width))
    }

    /// Linhas abrangidas pela seleção (um fim na coluna 0 não inclui a linha).
    var selectedLines: ClosedRange<Int> {
        let s = core.selectedLines()
        return Int(s.first)...Int(s.last)
    }

    /// Indenta (ou desindenta) as linhas, numa unidade de desfazer; a seleção passa a
    /// cobrir as linhas inteiras. Devolve o que mudou (vazio: nada).
    func indentLines(_ lines: ClosedRange<Int>, outdent: Bool, style: IndentStyle) -> [EditChange] {
        core.indentLines(first: UInt64(lines.lowerBound), last: UInt64(lines.upperBound), outdent: outdent,
                         style: IndentationData(useTabs: style.useTabs, width: UInt8(style.width))).map(EditChange.init)
    }

    /// Indentação do início da linha até o cursor (o Enter a repete).
    var leadingIndentation: String { core.leadingIndentation() }

    /// Enter com indentação automática (regras das chaves no núcleo), numa unidade de
    /// desfazer.
    func insertNewline() -> EditChange? {
        (try? core.insertNewline(newline: newline)).map(EditChange.init)
    }

    /// Operações de linha (bloco 5), cada uma numa unidade de desfazer; nil se nada mudou.
    func moveLines(up: Bool) -> EditChange? { core.moveLines(up: up).map(EditChange.init) }
    func duplicateLines() -> EditChange? { core.duplicateLines().map(EditChange.init) }
    func deleteLines() -> EditChange? { core.deleteLines().map(EditChange.init) }

    /// Digitar um fechamento numa linha só com indentação tira um nível; nil se não é o caso.
    func typeCloser(_ ch: String) -> EditChange? {
        core.typeCloser(ch: ch).map(EditChange.init)
    }
}

// MARK: - Destaque de sintaxe (bloco 6, ADR 0004)

/// Estilos de uma linha ou segmento, em UTF-16: trincas `[início, tamanho, estilo]`
/// planas, com o início relativo à peça (linha ou segmento).
typealias StyleRuns = [UInt32]

extension EditorDocument {
    /// Liga o destaque se `fileName` tem uma linguagem conhecida; devolve o trabalhador
    /// da fila de fundo (nil: sem destaque, e o destaque anterior é desligado).
    func enableSyntax(fileName: String) -> SyntaxWorker? {
        if let w = core.enableSyntax(fileName: fileName) { return w }
        core.disableSyntax()
        return nil
    }

    /// Pedido de destaque: `viewport` e `range` em bytes. Barato (cópia O(1)).
    func syntaxRequest(viewport: Range<Int>, range: Range<Int>) -> SyntaxJob? {
        core.syntaxRequestBytes(viewportStart: UInt64(viewport.lowerBound), viewportEnd: UInt64(viewport.upperBound),
                                rangeStart: UInt64(range.lowerBound), rangeEnd: UInt64(range.upperBound))
    }

    func acceptSyntax(_ outcome: SyntaxOutcome) -> Bool { core.acceptSyntax(outcome: outcome) }
    var highlightMode: HighlightModeKind? { core.highlightMode() }
    var highlightPartial: Bool { core.highlightPartial() }

    /// Estilos das linhas `first..<first+count` (só os primeiros `maxBytes` de cada),
    /// por linha.
    func syntaxLines(first: Int, count: Int, maxBytes: Int) -> [Int: StyleRuns] {
        Self.byLine(core.syntaxLines(firstLine: UInt64(first), count: UInt64(count), maxBytes: UInt64(maxBytes)))
    }

    /// Estilos do trecho `from..<to` (bytes na linha), relativos a `from`.
    func syntaxRuns(line: Int, from: Int, to: Int) -> StyleRuns {
        Self.byLine(core.syntaxRuns(line: UInt64(line), from: UInt64(from), to: UInt64(to)))[line] ?? []
    }

    private static func byLine(_ data: Data) -> [Int: StyleRuns] {
        var out: [Int: StyleRuns] = [:]
        data.withUnsafeBytes { raw in
            var i = 0
            while i + 16 <= raw.count {
                let line = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)))
                for k in 1...3 { out[line, default: []].append(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i + 4 * k, as: UInt32.self))) }
                i += 16
            }
        }
        return out
    }
}

extension EditorDocument {
    /// Liga o destaque com um trabalhador criado por `make` (testes: orçamento injetado).
    func enableSyntax(using make: (CoreDocument) -> SyntaxWorker?) -> SyntaxWorker? { make(core) }
}

// MARK: - Símbolos do documento (bloco 7)

/// Tipo de um símbolo (valores do núcleo).
enum DocumentSymbolKind: UInt8 {
    case function = 1, method, structure, enumeration, union, typeAlias, trait, module, macro, implementation

    /// Nome para a acessibilidade e para a interface.
    var name: String {
        switch self {
        case .function: "função"
        case .method: "método"
        case .structure: "struct"
        case .enumeration: "enum"
        case .union: "union"
        case .typeAlias: "tipo"
        case .trait: "trait"
        case .module: "módulo"
        case .macro: "macro"
        case .implementation: "bloco impl"
        }
    }
}

/// Um símbolo do documento; posições em bytes do documento.
struct DocumentSymbol: Equatable {
    let kind: DocumentSymbolKind
    let depth: Int
    let label: String
    let range: Range<Int>
    let nameRange: Range<Int>
    /// Linha do nome (a partir de 0).
    let line: Int
}

extension SyntaxOutcome {
    /// Símbolos deste resultado (nil: não pedidos, ou indisponíveis fora do modo completo).
    var documentSymbols: [DocumentSymbol]? {
        guard let list = symbols() else { return nil }
        let fields = Int(symbolEntryFields())
        let labels = Array(list.labels.utf8)
        var out: [DocumentSymbol] = []
        list.entries.withUnsafeBytes { raw in
            let n = raw.count / 8 / fields
            out.reserveCapacity(n)
            for i in 0..<n {
                func f(_ k: Int) -> Int { Int(raw.loadUnaligned(fromByteOffset: (i * fields + k) * 8, as: UInt64.self).littleEndian) }
                guard let kind = DocumentSymbolKind(rawValue: UInt8(truncatingIfNeeded: f(0))) else { continue }
                let o = f(6), len = f(7)
                guard o + len <= labels.count else { continue }
                out.append(DocumentSymbol(kind: kind, depth: f(1), label: String(decoding: labels[o..<(o + len)], as: UTF8.self),
                                          range: f(2)..<max(f(2), f(3)), nameRange: f(4)..<max(f(4), f(5)), line: f(8)))
            }
        }
        return out
    }
}

extension EditorDocument {
    /// Pedido de destaque que também pede os símbolos do documento.
    func symbolsRequest(viewport: Range<Int>, range: Range<Int>) -> SyntaxJob? {
        core.symbolsRequest(viewportStart: UInt64(viewport.lowerBound), viewportEnd: UInt64(viewport.upperBound),
                            rangeStart: UInt64(range.lowerBound), rangeEnd: UInt64(range.upperBound))
    }
}
