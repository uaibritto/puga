// Bloco 8, P4: adaptadores de observação do projeto (ADR 0006, T3, T3-K, T6, seção 6.2).
//
// - Os adaptadores só entregam ao núcleo "pasta X suja", caminhos de evento e sinais de
//   controle (perda, `MustScanSubDirs`, raiz mudou). Quem decide é a releitura (T4).
// - Projetos comuns: FSEvents na raiz, por item, `NoDefer`, `WatchRoot`, numa fila
//   própria (nunca a principal). Os caminhos chegam como `char*` e viram `Data` sem passar
//   por `String`; o núcleo compara em bytes e descarta o que não conhece (§5.2).
// - Pastas amplas: um descritor `O_EVTONLY` por pasta que o núcleo autorizou pelo
//   orçamento (kqueue, via `DispatchSource`). O descritor é conferido contra o
//   identificador da pasta; se não puder ser aberto, a pasta volta ao orçamento como
//   "não observada" e nada a observa de outro jeito.
// - A raiz usa o descritor `O_EVTONLY` do A2, **emprestado** pelo núcleo (não é fechado
//   aqui): numa pasta ampla, é o observador kqueue da raiz, sem um segundo descritor.

import CoreServices
import Darwin
import Foundation

/// Parâmetros de observação. Só a latência do FSEvents é valor aprovado (T3: 0,05 s);
/// os demais são de quem cria a sessão (o ADR deixa os valores para medição).
struct ProjectObservationSettings: Sendable {
    /// Latência do fluxo FSEvents (T3).
    var fseventsLatency: Double = 0.05
    /// Intervalo mínimo entre rodadas de releitura vindas de avisos (T4: "no máximo uma a
    /// cada 250 ms, valor a confirmar"). A primeira depois de um período quieto é imediata.
    var relistInterval: Double
    /// Intervalo da conferência periódica da raiz (ADR 0005, seção 3.2, item 5).
    var rootCheckInterval: Double
    /// Tempo limite da conferência: passado, "O volume não responde" (C4).
    var rootCheckTimeout: Double
}

/// Um evento do FSEvents: caminho em bytes e marcadores.
struct ProjectFSEvent: Sendable {
    let path: Data
    let flags: UInt32
}

// MARK: - FSEvents (projetos comuns)

final class ProjectFSEventsWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let box: Unmanaged<Handler>

    final class Handler {
        let deliver: ([ProjectFSEvent]) -> Void
        init(_ deliver: @escaping ([ProjectFSEvent]) -> Void) { self.deliver = deliver }
    }

    /// Começa a observar `path` (bytes). `nil` se o fluxo não puder ser criado.
    init?(path: Data, latency: Double, queue: DispatchQueue, deliver: @escaping ([ProjectFSEvent]) -> Void) {
        var p = path
        p.append(0)
        guard let cfPath = p.withUnsafeBytes({ CFStringCreateWithFileSystemRepresentation(nil, $0.bindMemory(to: CChar.self).baseAddress!) }) else { return nil }
        box = Unmanaged.passRetained(Handler(deliver))
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            let cPaths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var batch: [ProjectFSEvent] = []
            batch.reserveCapacity(count)
            for i in 0..<count {
                let c = cPaths[i]
                batch.append(ProjectFSEvent(path: Data(bytes: c, count: strlen(c)), flags: flags[i]))
            }
            handler.deliver(batch)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        guard let s = FSEventStreamCreate(nil, callback, &context, [cfPath] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else {
            box.release()
            return nil
        }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            stop()
            return nil
        }
    }

    /// Para, invalida e libera (T5: depois do `Stop`, o tratamento não é mais chamado).
    func stop() {
        guard let s = stream else { return }
        stream = nil
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        box.release()
    }

    deinit { stop() }

    /// Classificação dos marcadores (sinais de controle; o resto é só caminho).
    static func isLoss(_ f: UInt32) -> Bool { f & UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped) != 0 }
    static func isMustScan(_ f: UInt32) -> Bool { f & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
    static func isRootChanged(_ f: UInt32) -> Bool { f & UInt32(kFSEventStreamEventFlagRootChanged) != 0 }
    static func isHousekeeping(_ f: UInt32) -> Bool { f & UInt32(kFSEventStreamEventFlagHistoryDone | kFSEventStreamEventFlagEventIdsWrapped) != 0 }
}

// MARK: - kqueue (pastas amplas e a raiz)

/// Um descritor de pasta observado por kqueue (`DispatchSource`, `EVFILT_VNODE`).
final class ProjectFolderWatcher: @unchecked Sendable {
    let folder: UInt32
    let parent: UInt32?
    private let source: DispatchSourceFileSystemObject

    /// `owned`: o descritor é fechado ao cancelar; senão, é emprestado (o da raiz, do A2).
    init(fd: Int32, owned: Bool, folder: UInt32, parent: UInt32?, mask: DispatchSource.FileSystemEvent, queue: DispatchQueue, handler: @escaping (DispatchSource.FileSystemEvent) -> Void) {
        self.folder = folder
        self.parent = parent
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
        source.setEventHandler { [source] in handler(source.data) }
        if owned { source.setCancelHandler { close(fd) } }
        source.resume()
    }

    func cancel() { source.cancel() }
}

enum ProjectFolderOpen {
    case watcher(Int32)
    /// Sem descritor disponível (`EMFILE`, `ENFILE`): a pasta volta ao orçamento.
    case noDescriptor
    /// A pasta não está mais no caminho, ou o caminho leva a outra pasta.
    case moved
}

/// Abre uma pasta para observar, sem seguir links, e confere o identificador.
func projectOpenFolder(path: Data, expectedFileID: UInt64) -> ProjectFolderOpen {
    var p = path
    p.append(0)
    let fd = p.withUnsafeBytes { open($0.bindMemory(to: CChar.self).baseAddress!, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
    if fd < 0 {
        return errno == EMFILE || errno == ENFILE ? .noDescriptor : .moved
    }
    var st = stat()
    guard fstat(fd, &st) == 0, UInt64(st.st_ino) == expectedFileID else {
        close(fd)
        return .moved
    }
    return .watcher(fd)
}

/// Abre o `.gitignore` de uma pasta ampla para observar (ADR 0007, E2), sem seguir links,
/// e confere que é o arquivo regular listado (mesmo identificador).
func projectOpenRuleFile(path: Data, expectedFileID: UInt64) -> ProjectFolderOpen {
    var p = path
    p.append(0)
    let fd = p.withUnsafeBytes { open($0.bindMemory(to: CChar.self).baseAddress!, O_EVTONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
    if fd < 0 {
        return errno == EMFILE || errno == ENFILE ? .noDescriptor : .moved
    }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, UInt64(st.st_ino) == expectedFileID else {
        close(fd)
        return .moved
    }
    return .watcher(fd)
}
