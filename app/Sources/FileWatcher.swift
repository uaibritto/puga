// Observa o arquivo de um documento para perceber alterações feitas fora do Orka
// (bloco 4, D2). Eventos do kernel (kqueue, via DispatchSource) no arquivo e na pasta:
// gravação no lugar, troca atômica (outro editor grava um temporário e renomeia),
// remoção. Os eventos só disparam uma verificação; quem decide é a comparação do núcleo
// (identidade, tamanho e bytes), então eventos repetidos ou do próprio salvamento do
// Orka não têm efeito. Só lê metadados; não abre o arquivo para escrita.

import Foundation

@MainActor
final class FileWatcher {
    let path: String
    /// Chamado (na thread principal) depois de um evento, com uma pequena espera para
    /// juntar rajadas (uma gravação gera vários eventos).
    var onChange: (() -> Void)?
    var debounce: TimeInterval = 0.1

    private var fileSource: DispatchSourceFileSystemObject?
    private var dirSource: DispatchSourceFileSystemObject?
    private var watchedInode: ino_t = 0
    private var pending: DispatchWorkItem?
    /// Identidade, tamanho e datas na última verificação: um evento sem mudança neles
    /// (por exemplo, outro arquivo da mesma pasta) não dispara a comparação de bytes.
    private var lastSignature: [Int64] = []

    init(path: String) {
        self.path = path
    }

    func start() {
        lastSignature = signature()
        armDirectory()
        armFile()
    }

    private func signature() -> [Int64] {
        var st = stat()
        guard stat(path, &st) == 0 else { return [] }
        return [Int64(st.st_dev), Int64(bitPattern: UInt64(st.st_ino)), Int64(st.st_size), Int64(st.st_mtimespec.tv_sec), Int64(st.st_mtimespec.tv_nsec),
                Int64(st.st_ctimespec.tv_sec), Int64(st.st_ctimespec.tv_nsec)]
    }

    func stop() {
        pending?.cancel()
        pending = nil
        fileSource?.cancel()
        dirSource?.cancel()
        fileSource = nil
        dirSource = nil
    }

    /// Volta a observar o arquivo se o caminho aponta para outro (troca atômica) ou
    /// se ele reapareceu.
    func rearmIfNeeded() {
        var st = stat()
        let current: ino_t = stat(path, &st) == 0 ? st.st_ino : 0
        if current != watchedInode || fileSource == nil { armFile() }
    }

    private func armFile() {
        fileSource?.cancel()
        fileSource = nil
        watchedInode = 0
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        var st = stat()
        if fstat(fd, &st) == 0 { watchedInode = st.st_ino }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke, .link], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.eventArrived() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileSource = source
    }

    private func armDirectory() {
        dirSource?.cancel()
        let dir = (path as NSString).deletingLastPathComponent
        let fd = open(dir, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.eventArrived() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        dirSource = source
    }

    private func eventArrived() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = nil
                self.rearmIfNeeded()
                let now = self.signature()
                guard now != self.lastSignature else { return }
                self.lastSignature = now
                self.onChange?()
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: item)
    }
}
