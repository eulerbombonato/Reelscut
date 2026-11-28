import Foundation
import os

// MARK: - Estados (6.4)

/// ```
/// na_fila ──> processando ──> pronto
///    │             │
///    │             ├──> falhou ──(tentar de novo)──> na_fila
///    │             │
///    └─────────────┴──> cancelado
/// ```
public enum ClipState: Sendable, Equatable {
    case naFila
    case processando
    case pronto(URL)
    case falhou(String)
    case cancelado

    public var titulo: String {
        switch self {
        case .naFila: return "Na fila"
        case .processando: return "Processando"
        case .pronto: return "Pronto"
        case .falhou: return "Falhou"
        case .cancelado: return "Cancelado"
        }
    }

    /// Transições permitidas pelo diagrama.
    public func canTransition(to next: ClipState) -> Bool {
        switch (self, next) {
        case (.naFila, .processando),
             (.naFila, .cancelado),
             (.processando, .pronto),
             (.processando, .falhou),
             (.processando, .cancelado),
             (.falhou, .naFila):
            return true
        default:
            return false
        }
    }

    public var isFinished: Bool {
        switch self {
        case .pronto, .falhou, .cancelado: return true
        case .naFila, .processando: return false
        }
    }
}

public struct ClipJob: Sendable, Equatable, Identifiable {
    /// Igual a `segment.index`.
    public let id: Int
    public let segment: ClipSegment
    public var state: ClipState
    public var progress: Double
}

public struct QueueSnapshot: Sendable, Equatable {
    public var clips: [ClipJob]
    public var overallProgress: Double
    public var isRunning: Bool

    public static let empty = QueueSnapshot(clips: [], overallProgress: 0, isRunning: false)
}

public struct ExportRequest: Sendable {
    public let source: URL
    public let originalBaseName: String
    public let segments: [ClipSegment]
    public let mode: ReframeMode
    public let webcamCutout: WebcamCutout
    public let captionSettings: CaptionSettings
    public let captionCues: [CaptionCue]
    public let destinationFolder: URL
    /// Bookmark da pasta, guardado junto de cada registro de parcial.
    public let folderBookmark: Data
    /// Área do quadro codificado da origem (paralelismo adaptativo, 6.7);
    /// nil = desconhecida (não reduz o paralelismo).
    public let sourcePixelArea: Int?

    public init(source: URL, originalBaseName: String, segments: [ClipSegment],
                mode: ReframeMode, webcamCutout: WebcamCutout = .default,
                captionSettings: CaptionSettings = .default,
                captionCues: [CaptionCue] = [],
                destinationFolder: URL, folderBookmark: Data,
                sourcePixelArea: Int? = nil) {
        self.source = source
        self.originalBaseName = originalBaseName
        self.segments = segments
        self.mode = mode
        self.webcamCutout = webcamCutout
        self.captionSettings = captionSettings
        self.captionCues = captionCues
        self.destinationFolder = destinationFolder
        self.folderBookmark = folderBookmark
        self.sourcePixelArea = sourcePixelArea
    }
}

public struct SpaceEstimate: Sendable, Equatable {
    public let required: Int64
    public let available: Int64
    public var isEnough: Bool { OutputNaming.hasEnoughSpace(required: required, available: available) }
}

public enum ExportQueueError: Error, LocalizedError, Equatable {
    case espacoInsuficiente(necessario: Int64, disponivel: Int64)
    case exportacaoEmAndamento
    case nadaParaExportar
    case clipeNaoPodeSerRetentado
    case nomesEsgotados
    case registroFalhou
    /// 6.7: arquivo de origem inacessível (ex.: disco desconectado).
    case origemIndisponivel
    /// 6.7: pasta de destino inacessível (ex.: disco desconectado).
    case destinoIndisponivel
    /// 6.7: a gravação falhou por disco cheio, mas o espaço livre consultado
    /// depois já cobre a estimativa do clipe (ex.: outro processo liberou
    /// espaço, ou a estimativa ficou abaixo do real). "Necessário X,
    /// disponível Y" seria contraditório.
    case discoCheioDuranteGravacao

    public var errorDescription: String? {
        switch self {
        case let .espacoInsuficiente(necessario, disponivel):
            let f = ByteCountFormatter()
            f.countStyle = .file
            return "Espaço insuficiente no disco de destino: necessário \(f.string(fromByteCount: necessario)), disponível \(f.string(fromByteCount: disponivel))."
        case .exportacaoEmAndamento:
            return "Já existe uma exportação em andamento."
        case .nadaParaExportar:
            return "Não há clipes para exportar."
        case .clipeNaoPodeSerRetentado:
            return "Só é possível tentar de novo um clipe que falhou."
        case .nomesEsgotados:
            return "Não foi possível encontrar um nome livre para o clipe."
        case .registroFalhou:
            return "Não foi possível registrar o arquivo temporário."
        case .origemIndisponivel:
            return "O vídeo de origem ficou indisponível (o disco foi desconectado?). Reconecte e tente de novo."
        case .destinoIndisponivel:
            return "A pasta de destino ficou indisponível (o disco foi desconectado?). Reconecte e tente de novo."
        case .discoCheioDuranteGravacao:
            return "O disco ficou cheio durante a gravação do clipe. Libere espaço no disco de destino e tente de novo."
        }
    }
}

// MARK: - Fila

/// Paralelismo (até 2 clipes, adaptativo em 6.7), estados, ciclo de vida dos
/// parciais e finalização exclusiva (6.4, 6.5). É a ÚNICA dona do ciclo de
/// vida dos arquivos: registra (antes de criar), finaliza e apaga os parciais.
public actor ExportQueue {
    private var exporter: any ClipExporting
    private let registry: PartialRegistry
    private let renamer: FileRenaming
    private let volumes: VolumeInspecting
    private let profile: ExportProfile
    /// Teto fixo (parâmetro do init ou do perfil); o adaptativo nunca passa dele.
    private let maxConcurrent: Int
    private let activity: ActivityControlling
    private let thermal: ThermalStateProviding
    private let availability: ResourceAvailability
    /// Limite de sufixos " (n)" antes de desistir.
    private let maxSuffixAttempts = 10_000
    /// Somente eventos sem dados (estados e códigos de erro). Nunca caminhos.
    private let logger = Logger(subsystem: "local.cortadorreels", category: "ExportQueue")

    private var request: ExportRequest?
    private var jobs: [ClipJob] = []
    private var inProgressPartials: Set<String> = []
    private var runner: Task<Void, Never>?
    private var cancelRequested = false
    private var observers: [UUID: AsyncStream<QueueSnapshot>.Continuation] = [:]

    public init(exporter: any ClipExporting,
                registry: PartialRegistry,
                renamer: FileRenaming = DarwinExclusiveRenamer(),
                volumes: VolumeInspecting = SystemVolumeInspector(),
                profile: ExportProfile = .reels,
                maxConcurrent: Int? = nil,
                activity: ActivityControlling = SystemActivity(),
                thermal: ThermalStateProviding = SystemThermalState(),
                availability: ResourceAvailability = SystemResourceAvailability()) {
        self.exporter = exporter
        self.registry = registry
        self.renamer = renamer
        self.volumes = volumes
        self.profile = profile
        self.maxConcurrent = max(1, maxConcurrent ?? profile.maxConcurrentClips)
        self.activity = activity
        self.thermal = thermal
        self.availability = availability
    }

    /// Paralelismo para o PRÓXIMO clipe (6.7): reavaliado antes de cada início.
    private func currentConcurrencyLimit() -> Int {
        let adaptive = ConcurrencyPolicy.maxConcurrentClips(pixelArea: request?.sourcePixelArea,
                                                            thermalState: thermal.thermalState,
                                                            profile: profile)
        return max(1, min(maxConcurrent, adaptive))
    }

    // MARK: Observação

    public func snapshot() -> QueueSnapshot {
        let overall = jobs.isEmpty ? 0 : jobs.reduce(0) { $0 + $1.progress } / Double(jobs.count)
        return QueueSnapshot(clips: jobs, overallProgress: overall, isRunning: runner != nil)
    }

    /// Fluxo de estados e progresso (por clipe e geral).
    public func updates() -> AsyncStream<QueueSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<QueueSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        continuation.yield(snapshot())
        return stream
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    private func broadcast() {
        let s = snapshot()
        for continuation in observers.values { continuation.yield(s) }
    }

    // MARK: Espaço em disco

    public func spaceEstimate(for request: ExportRequest) throws -> SpaceEstimate {
        try spaceEstimate(segments: request.segments, folder: request.destinationFolder)
    }

    private func spaceEstimate(segments: [ClipSegment], folder: URL) throws -> SpaceEstimate {
        let required = OutputNaming.estimatedBytes(for: segments, profile: profile)
        let available = try volumes.availableCapacityForImportantUsage(at: folder)
        return SpaceEstimate(required: required, available: available)
    }

    /// Passos de início de exportação (6.4, 6.5), comuns a `run` e `retry`:
    /// verifica o espaço dos clipes que vão começar (se insuficiente, NÃO
    /// começa) e varre os parciais órfãos da pasta.
    private func prepareStart(segments: [ClipSegment], folder: URL) throws {
        let estimate = try spaceEstimate(segments: segments, folder: folder)
        guard estimate.isEnough else {
            throw ExportQueueError.espacoInsuficiente(necessario: estimate.required,
                                                      disponivel: estimate.available)
        }
        try registry.sweep(folder: folder, excluding: inProgressPartials)
    }

    // MARK: Execução

    /// Verifica o espaço (se insuficiente, NÃO começa), varre parciais
    /// órfãos da pasta e processa todos os clipes. Retorna quando todos
    /// terminarem (pronto, falhou ou cancelado).
    public func run(_ request: ExportRequest) async throws {
        guard runner == nil else { throw ExportQueueError.exportacaoEmAndamento }
        guard !request.segments.isEmpty else { throw ExportQueueError.nadaParaExportar }

        try prepareStart(segments: request.segments, folder: request.destinationFolder)

        self.request = request
        cancelRequested = false
        jobs = request.segments.map { ClipJob(id: $0.index, segment: $0, state: .naFila, progress: 0) }
        broadcast()
        await drain()
    }

    /// "Tentar de novo": clipe `falhou` volta para `na_fila`. Opcionalmente
    /// troca o exportador (ex.: o real, depois de um dublê que falhou).
    /// É um início de exportação: verifica o espaço do clipe reenviado (se
    /// insuficiente, o clipe continua `falhou` e o erro é lançado) e varre os
    /// parciais órfãos da pasta, como em `run`.
    public func retry(_ id: Int, using newExporter: (any ClipExporting)? = nil) async throws {
        guard let i = jobs.firstIndex(where: { $0.id == id }), case .falhou = jobs[i].state,
              let request else {
            throw ExportQueueError.clipeNaoPodeSerRetentado
        }
        try prepareStart(segments: [jobs[i].segment], folder: request.destinationFolder)
        if let newExporter { exporter = newExporter }
        cancelRequested = false
        transition(id, to: .naFila)

        // Se uma rodada ainda estiver em andamento, espera; ela pode pegar o clipe.
        if let current = runner { await current.value }
        if runner == nil, jobs.first(where: { $0.id == id })?.state == .naFila {
            await drain()
        }
    }

    /// Cancelar: `na_fila` e `processando` → `cancelado`; a gravação em
    /// andamento é interrompida (cancelamento da Task → cancelWriting) e os
    /// parciais são apagados. Clipes `pronto` permanecem.
    public func cancelAll() {
        cancelRequested = true
        for i in jobs.indices where jobs[i].state == .naFila {
            jobs[i].state = .cancelado
        }
        runner?.cancel()
        broadcast()
        logger.info("Exportação cancelada pelo usuário")
    }

    private func drain() async {
        // 6.7: sem App Nap nem repouso por inatividade durante a rodada.
        // Exatamente um end para cada begin (fim, cancelamento ou erro).
        let token = activity.begin(reason: "Exportando clipes do Cortador Reels")
        defer { activity.end(token) }

        // O próprio Task limpa `runner` antes de terminar, para que quem
        // aguarda `runner.value` (ex.: retry) já o encontre nil em seguida.
        let task = Task {
            await self.processPending()
            await self.clearRunner()
        }
        runner = task
        broadcast()
        await task.value
        broadcast()
    }

    private func clearRunner() {
        runner = nil
    }

    private func processPending() async {
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            while true {
                // Limite reavaliado a cada início (área da origem e estado térmico).
                while running < currentConcurrencyLimit(), !Task.isCancelled, !cancelRequested,
                      let id = nextQueuedJobID() {
                    transition(id, to: .processando)
                    group.addTask { await self.process(id) }
                    running += 1
                }
                guard running > 0 else { break }
                await group.next()
                running -= 1
            }
        }
    }

    private func nextQueuedJobID() -> Int? {
        jobs.first(where: { $0.state == .naFila })?.id
    }

    private func process(_ id: Int) async {
        guard let request, let job = jobs.first(where: { $0.id == id }) else { return }
        let total = request.segments.count
        let base = OutputNaming.baseName(original: request.originalBaseName,
                                         index: job.segment.index + 1,
                                         total: total)
        let partialName = OutputNaming.partialName(forBase: base, profile: profile)
        let partialURL = request.destinationFolder.appendingPathComponent(partialName)

        // 6.7: antes de cada clipe, origem e destino acessíveis e espaço
        // suficiente. Se não, o clipe falha SEM criar parcial.
        do {
            try preflight(id, request: request)
        } catch {
            logger.error("Clipe não iniciado (código \(Self.code(of: error), privacy: .public))")
            transition(id, to: .falhou(Self.message(for: error, cleaned: true)))
            return
        }

        // Registrar ANTES de criar o arquivo.
        let recordID: UUID
        do {
            recordID = try registry.register(partialURL: partialURL, folderBookmark: request.folderBookmark)
        } catch {
            logger.error("Falha ao registrar parcial (código \((error as NSError).code, privacy: .public))")
            transition(id, to: .falhou(ExportQueueError.registroFalhou.errorDescription ?? ""))
            return
        }
        inProgressPartials.insert(partialName)
        defer { inProgressPartials.remove(partialName) }

        let exporter = self.exporter
        do {
            try Task.checkCancellation()
            try await exporter.export(source: request.source,
                                      segment: job.segment,
                                      mode: request.mode,
                                      webcamCutout: request.webcamCutout,
                                      captionSettings: request.captionSettings,
                                      captionCues: request.captionCues,
                                      to: partialURL,
                                      progress: { [weak self] value in
                                          Task { await self?.setProgress(id, value) }
                                      })
            try Task.checkCancellation()
            if cancelRequested { throw CancellationError() }

            let finalURL = try finalizeClip(partialURL: partialURL, base: base,
                                            folder: request.destinationFolder)
            do {
                try registry.unregister(recordID)
            } catch {
                // O arquivo já foi finalizado; o registro restante é inócuo
                // (na abertura, o parcial não existe e o registro é removido).
                logger.error("Falha ao remover registro (código \((error as NSError).code, privacy: .public))")
            }
            transition(id, to: .pronto(finalURL))
        } catch {
            let cancelled = Task.isCancelled || cancelRequested || error is CancellationError
            let cleaned = removePartialAndUnregister(partialURL, recordID: recordID)
            if cancelled {
                transition(id, to: .cancelado)
            } else {
                let classified = classify(error, request: request, segment: job.segment)
                logger.error("Clipe falhou (código \(Self.code(of: classified), privacy: .public))")
                transition(id, to: .falhou(Self.message(for: classified, cleaned: cleaned)))
            }
        }
    }

    /// Finalização exclusiva, serializada no actor (uma por vez).
    /// - `renamex_np(RENAME_EXCL)`; EEXIST → próximo sufixo " (n)".
    /// - ENOTSUP → se o destino existe, próximo sufixo; senão `moveItem`.
    /// - Qualquer outro erro é propagado (o clipe vai para `falhou`).
    /// Nada é sobrescrito.
    public func finalizeClip(partialURL: URL, base: String, folder: URL) throws -> URL {
        let fileManager = FileManager.default
        for attempt in 0..<maxSuffixAttempts {
            let name = OutputNaming.candidate(base: base, attempt: attempt, profile: profile)
            let destination = folder.appendingPathComponent(name)
            do {
                try renamer.renameExclusive(from: partialURL, to: destination)
                return destination
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            } catch let error as POSIXError where error.code == .ENOTSUP {
                if fileManager.fileExists(atPath: destination.path) { continue }
                // Seguro: a finalização já é serializada no actor; moveItem não sobrescreve.
                try fileManager.moveItem(at: partialURL, to: destination)
                return destination
            }
        }
        throw ExportQueueError.nomesEsgotados
    }

    // MARK: Robustez (6.7)

    /// Origem e destino acessíveis; espaço para este clipe mais o restante dos
    /// clipes em andamento.
    private func preflight(_ id: Int, request: ExportRequest) throws {
        guard availability.isAvailable(request.destinationFolder) else {
            throw ExportQueueError.destinoIndisponivel
        }
        guard availability.isAvailable(request.source) else {
            throw ExportQueueError.origemIndisponivel
        }
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        var frames = job.segment.frameCount
        for other in jobs where other.id != id && other.state == .processando {
            frames += Int((Double(other.segment.frameCount) * (1 - other.progress)).rounded(.up))
        }
        let required = OutputNaming.estimatedBytes(totalFrames: frames, profile: profile)
        let available = try volumes.availableCapacityForImportantUsage(at: request.destinationFolder)
        guard OutputNaming.hasEnoughSpace(required: required, available: available) else {
            throw ExportQueueError.espacoInsuficiente(necessario: required, disponivel: available)
        }
    }

    /// Traduz o erro do exportador para a causa que o usuário entende:
    /// destino ou origem indisponível (verificados agora) e disco cheio.
    private func classify(_ error: Error, request: ExportRequest, segment: ClipSegment) -> Error {
        if !availability.isAvailable(request.destinationFolder) { return ExportQueueError.destinoIndisponivel }
        if !availability.isAvailable(request.source) { return ExportQueueError.origemIndisponivel }
        if IOErrorClassifier.isOutOfSpace(error) {
            let required = OutputNaming.estimatedBytes(for: [segment], profile: profile)
            let available: Int64
            do {
                available = try volumes.availableCapacityForImportantUsage(at: request.destinationFolder)
            } catch {
                // Sem o número real, não exibe "disponível 0" inventado: usa a
                // mensagem sem números. O clipe vai para `falhou` do mesmo jeito.
                logger.error("Falha ao consultar espaço livre (código \(Self.code(of: error), privacy: .public))")
                return ExportQueueError.discoCheioDuranteGravacao
            }
            guard OutputNaming.hasEnoughSpace(required: required, available: available) else {
                return ExportQueueError.espacoInsuficiente(necessario: required, disponivel: available)
            }
            return ExportQueueError.discoCheioDuranteGravacao
        }
        return error
    }

    /// Código numérico para log (nunca caminhos nem mensagens com nomes).
    static func code(of error: Error) -> Int {
        (error as NSError).code
    }

    // MARK: Auxiliares

    private func setProgress(_ id: Int, _ value: Double) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state == .processando else { return }
        jobs[i].progress = max(jobs[i].progress, min(max(value, 0), 1))
        broadcast()
    }

    private func transition(_ id: Int, to next: ClipState) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let current = jobs[i].state
        guard current.canTransition(to: next) else {
            // Ex.: clipe já `cancelado` por cancelAll quando o processamento termina.
            logger.debug("Transição ignorada: \(current.titulo, privacy: .public) → \(next.titulo, privacy: .public)")
            return
        }
        jobs[i].state = next
        switch next {
        case .pronto: jobs[i].progress = 1
        case .naFila: jobs[i].progress = 0
        default: break
        }
        broadcast()
    }

    /// Apaga o parcial (se existir) e remove o registro. Se não conseguir
    /// apagar, mantém o registro para a limpeza na próxima abertura.
    private func removePartialAndUnregister(_ url: URL, recordID: UUID) -> Bool {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                logger.error("Falha ao apagar parcial (código \((error as NSError).code, privacy: .public))")
                return false
            }
        }
        do {
            try registry.unregister(recordID)
        } catch {
            logger.error("Falha ao remover registro (código \((error as NSError).code, privacy: .public))")
        }
        return true
    }

    /// Mensagem para a interface, sem caminhos nem nomes de arquivo.
    static func message(for error: Error, cleaned: Bool) -> String {
        var text: String
        if let known = error as? ClipExportError {
            text = known.errorDescription ?? "Falha ao exportar o clipe."
        } else if let known = error as? ExportQueueError {
            text = known.errorDescription ?? "Falha ao exportar o clipe."
        } else if let posix = error as? POSIXError {
            text = "Falha ao gravar o clipe (erro \(posix.code.rawValue))."
        } else {
            text = "Falha ao exportar o clipe (código \((error as NSError).code))."
        }
        if !cleaned {
            text += " O arquivo temporário será removido na próxima abertura."
        }
        return text
    }
}
