// Recuperação após falha (bloco 4, D2).
//
// - Pasta privada do app (~/Library/Application Support/dev.orka.Orka/Recovery.noindex):
//   do usuário, 0700, fora do backup do Time Machine e da indexação do Spotlight; sem
//   rede nem sincronização. Os arquivos têm permissão 0600 (núcleo, recovery.rs).
// - Cada documento com alterações não salvas (com ou sem título) tem uma cópia, gravada
//   2 s depois da última alteração e, durante digitação contínua, pelo menos a cada
//   30 s. A cópia é instantânea (rope compartilhada) e a gravação roda numa fila em
//   segundo plano, sem bloquear a digitação.
// - Salvar, descartar ou voltar ao estado salvo apaga a cópia. Gravações e remoções
//   passam pela mesma fila, em ordem: uma remoção nunca é desfeita por uma gravação
//   anterior que termina depois.
// - Ao abrir, as cópias que sobraram (falha, encerramento forçado) são restauradas;
//   as danificadas vão para "Danificadas" (na mesma pasta privada) e o usuário é
//   avisado; temporários de gravações interrompidas são removidos (nunca são a cópia
//   válida). Um bloqueio (`flock`) impede que duas instâncias disputem as cópias.

import AppKit
import QuartzCore

final class RecoveryStore: @unchecked Sendable {
    let directory: URL
    /// Gravações e remoções, em ordem, fora da thread principal.
    let queue = DispatchQueue(label: "dev.orka.recovery", qos: .utility)
    /// Por que a recuperação não está disponível (pasta insegura), ou nil.
    private(set) var unavailableReason: String?
    private var lockDescriptor: Int32 = -1

    static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("dev.orka.Orka", isDirectory: true).appendingPathComponent("Recovery.noindex", isDirectory: true)
    }

    init(directory: URL) {
        self.directory = directory
    }

    deinit {
        if lockDescriptor >= 0 { close(lockDescriptor) }
    }

    var damagedDirectory: URL { directory.appendingPathComponent("Danificadas", isDirectory: true) }

    /// Prepara a pasta (0700, fora do backup) e tenta o bloqueio exclusivo. Devolve
    /// `true` se esta instância cuida das cópias deixadas por uma falha.
    @discardableResult
    func prepare() -> Bool {
        do {
            try RecoveryFiles.prepare(directory)
        } catch {
            unavailableReason = Self.describe(error)
            return false
        }
        unavailableReason = nil
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // Time Machine (atributo local, sem rede)
        var dir = directory
        try? dir.setResourceValues(values)
        if lockDescriptor < 0 {
            lockDescriptor = open(directory.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        return lockDescriptor >= 0 && flock(lockDescriptor, LOCK_EX | LOCK_NB) == 0
    }

    /// Solta o bloqueio (outra instância pode cuidar das cópias).
    func relinquish() {
        if lockDescriptor >= 0 {
            close(lockDescriptor)
            lockDescriptor = -1
        }
    }

    /// Caminho da cópia do documento `id`.
    func fileURL(for id: String) -> URL {
        directory.appendingPathComponent("\(id).\(RecoveryFiles.fileExtension)")
    }

    struct Scan {
        var recovered: [RecoveredDocument] = []
        /// Nomes das cópias danificadas (movidas para "Danificadas").
        var damaged: [String] = []
        /// Temporários de gravações interrompidas removidos.
        var removedTemporaries = 0
    }

    /// Lê as cópias que sobraram. Só deve ser chamado por quem tem o bloqueio.
    func scan() -> Scan {
        var result = Scan()
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return result }
        for name in names where RecoveryFiles.isTemporary(name) {
            if (try? fm.removeItem(at: directory.appendingPathComponent(name))) != nil { result.removedTemporaries += 1 }
        }
        for name in names.sorted() where name.hasSuffix(".\(RecoveryFiles.fileExtension)") {
            let url = directory.appendingPathComponent(name)
            do {
                result.recovered.append(try RecoveryFiles.read(url))
            } catch .io {
                // Não deu para ler agora (permissão, E/S): fica onde está, para a próxima vez.
                result.damaged.append(name)
            } catch {
                quarantine(url)
                result.damaged.append(name)
            }
        }
        result.recovered.sort { $0.created < $1.created }
        return result
    }

    /// Move uma cópia danificada para "Danificadas" (privada, 0700), sem apagar.
    private func quarantine(_ url: URL) {
        let fm = FileManager.default
        try? RecoveryFiles.prepare(damagedDirectory)
        var dest = damagedDirectory.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            dest = damagedDirectory.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(url.lastPathComponent)")
        }
        try? fm.moveItem(at: url, to: dest)
    }

    static func describe(_ error: RecoveryError) -> String {
        switch error {
        case .unsafe(let reason): reason
        case .corrupt(let reason): "cópia danificada (\(reason))"
        case .noSpace: "sem espaço em disco"
        case .io(let message): message
        }
    }
}

/// Cópia de recuperação de um documento: quando gravar e quando apagar.
@MainActor
final class RecoveryTracker {
    let id: String
    let store: RecoveryStore
    /// Pausa sem alterações antes de gravar.
    var idleDelay: TimeInterval = 2
    /// Intervalo máximo entre gravações durante alterações contínuas.
    var maxDelay: TimeInterval = 30
    /// Cópia instantânea e rótulo, ou nil se não há o que proteger.
    var snapshot: () -> (RecoverySnapshotHandle, String)? = { nil }
    /// Chamado quando uma gravação termina (situação mostrada na janela).
    var onStateChange: (() -> Void)?
    /// Instrumentação (testes): instantes das gravações concluídas.
    private(set) var completedWrites: [Date] = []

    /// Última gravação falhou (a cópia anterior, se houver, continua válida).
    private(set) var lastError: RecoveryError?
    private var idleTimer: Timer?
    private var maxTimer: Timer?
    private var lastChange: CFTimeInterval = 0
    /// Pode existir uma cópia em disco (ou uma gravação a caminho).
    private var hasCopy = false
    /// Relógio (injetável nos testes).
    var clock: () -> CFTimeInterval = CACurrentMediaTime
    /// Muda a cada descarte: gravações iniciadas antes não alteram mais o estado.
    private var generation = 0

    init(id: String = UUID().uuidString, store: RecoveryStore) {
        self.id = id
        self.store = store
    }

    var fileURL: URL { store.fileURL(for: id) }
    var isScheduled: Bool { idleTimer != nil || maxTimer != nil }

    /// Depois de cada alteração: agenda a gravação, ou apaga a cópia se o documento
    /// voltou ao estado salvo.
    func documentChanged(modified: Bool) {
        guard modified else {
            if isScheduled || hasCopy { discard() }
            return
        }
        hasCopy = true
        // Sem criar um timer por tecla: o timer da pausa confere, ao disparar, se houve
        // alteração depois de agendado e, se houve, espera o resto.
        lastChange = clock()
        if idleTimer == nil { idleTimer = schedule(idleDelay, idle: true) }
        if maxTimer == nil { maxTimer = schedule(maxDelay, idle: false) }
    }

    private func schedule(_ delay: TimeInterval, idle: Bool) -> Timer {
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { idle ? self?.idleFired() : self?.flush() }
        }
        RunLoop.main.add(t, forMode: .common) // também com alertas e painéis abertos
        return t
    }

    private func idleFired() {
        idleTimer = nil
        let quiet = clock() - lastChange
        if quiet + 0.005 < idleDelay {
            idleTimer = schedule(idleDelay - quiet, idle: true)
        } else {
            flush()
        }
    }

    private func cancelTimers() {
        idleTimer?.invalidate()
        maxTimer?.invalidate()
        idleTimer = nil
        maxTimer = nil
    }

    /// Grava agora (em segundo plano).
    func flush() {
        cancelTimers()
        guard let (copy, label) = snapshot() else { return }
        let directory = store.directory, id = id, gen = generation
        store.queue.async { [weak self] in
            let result: Result<Void, RecoveryError>
            do { try copy.write(directory: directory, id: id, label: label); result = .success(()) } catch { result = .failure((error as? RecoveryError) ?? .io(String(describing: error))) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finished(result, generation: gen) }
            }
        }
    }

    private func finished(_ result: Result<Void, RecoveryError>, generation gen: Int) {
        guard gen == generation else { return } // descartado depois de iniciada
        switch result {
        case .success:
            lastError = nil
            completedWrites.append(Date())
        case .failure(let e):
            lastError = e
        }
        onStateChange?()
    }

    /// Apaga a cópia (salvo, descartado ou de volta ao estado salvo).
    func discard() {
        cancelTimers()
        hasCopy = false
        generation += 1
        lastError = nil
        let url = fileURL
        store.queue.async {
            // Só um arquivo comum com o nome deste documento, dentro da pasta privada.
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), attrs[.type] as? FileAttributeType == .typeRegular {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Espera as gravações e remoções pendentes (saída do app, testes).
    nonisolated func drain() {
        store.queue.sync {}
    }
}
