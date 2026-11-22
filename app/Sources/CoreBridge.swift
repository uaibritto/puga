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
    case externallyModified(reason: String)
    case permissionDenied(step: String)
    case io(step: String, message: String)
}

/// Documento aberto no núcleo. Não guarda cópia do texto: o núcleo é a única fonte.
final class EditorDocument {
    private let core: CoreDocument

    private init(core: CoreDocument) {
        self.core = core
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
        case .ExternallyModified(let reason): self = .externallyModified(reason: reason)
        case .PermissionDenied(let step): self = .permissionDenied(step: stepLabel(step))
        case .Io(let step, let message): self = .io(step: stepLabel(step), message: message)
        }
    }
}
