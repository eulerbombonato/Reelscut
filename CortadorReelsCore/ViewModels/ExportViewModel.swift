import Foundation
import Combine
import CortadorReelsCore

/// Abre a pasta de destino no Finder (implementado no App com NSWorkspace).
@MainActor
public protocol FinderOpening: AnyObject {
    func revealFolder(_ url: URL)
}

/// Seletor do arquivo de vídeo (implementado no App com NSOpenPanel).
@MainActor
public protocol VideoFilePicking: AnyObject {
    func pickVideo() async -> URL?
}

/// Estado da tela da fatia 1 (entrada, modo automático, saída e progresso).
/// Não importa AppKit: recebe os seletores e o Finder por protocolo.
///
/// Fatia 1.1: fica no pacote (alvo CortadorReelsViewModels) para que os testes
/// XCTest o exercitem diretamente (critério 15, N2).
@MainActor
public final class ExportViewModel: ObservableObject {

    // MARK: Entrada
    @Published public private(set) var selectedFileName: String?
    @Published public private(set) var validatedInput: ValidatedInput?
    @Published public private(set) var inputErrorMessage: String?
    @Published public private(set) var isInspecting = false

    // MARK: Configuração
    @Published public var clipDuration: Int {
        didSet {
            let clamped = profile.clampClipDuration(clipDuration)
            if clamped != clipDuration { clipDuration = clamped }
            preferences.defaultClipDuration = clamped
            suggestedSegments = nil
            selectedSuggestedIndices = []
        }
    }
    @Published public var reelCount: Int {
        didSet {
            if reelCount < 1 { reelCount = 1 }
            preferences.defaultReelCount = reelCount
            suggestedSegments = nil
            selectedSuggestedIndices = []
        }
    }
    @Published public var mode: ReframeMode {
        didSet { preferences.defaultReframeMode = mode }
    }
    @Published public var webcamCutout: WebcamCutout {
        didSet { preferences.defaultWebcamCutout = webcamCutout }
    }
    @Published public private(set) var suggestedSegments: [ClipSegment]?
    @Published public var selectedSuggestedIndices: Set<Int> = []
    @Published public private(set) var isManualSelectionActive = false
    @Published public private(set) var manualSegments: [ClipSegment] = []
    @Published public private(set) var manualSelectionStartSeconds: Double = 0
    @Published public private(set) var manualSelectionEndSeconds: Double = 3
    @Published public private(set) var manualSelectionError: String?
    @Published public private(set) var isAnalyzingSpeech = false
    @Published public private(set) var speechAnalysisProgress: Double = 0
    @Published public private(set) var destinationName: String?

    // MARK: Exportação
    @Published public private(set) var clips: [ClipJob] = []
    @Published public private(set) var overallProgress: Double = 0
    /// Tempo restante estimado (média móvel, 6.7); nil sem estimativa.
    @Published public private(set) var remainingTimeText: String?
    @Published public private(set) var isExporting = false
    @Published public private(set) var spaceMessage: String?
    @Published public private(set) var generalError: String?
    @Published public private(set) var lastDestination: URL?

    public let profile: ExportProfile
    private let inspector: AssetInspector
    private let queue: ExportQueue
    private let destination: DestinationAccess
    private let preferences: Preferences
    private let folderPicker: FolderPicking
    private let filePicker: VideoFilePicking
    private let finder: FinderOpening
    private let speechTranscriber: SpeechTranscribing
    /// Relógio monotônico (segundos) do tempo restante; injetável nos testes.
    private let now: () -> TimeInterval
    private var estimator: RemainingTimeEstimator
    private var lastSource: URL?
    private var transcriptWords: [TranscriptWord]?
    private var speechAnalysisStartedAt: TimeInterval?
    private var speechAnalysisID = UUID()
    /// Observação da fila. Guardada num contêiner `let` e Sendable para que o
    /// `deinit` (não isolado ao MainActor) possa cancelá-la sem acessar estado
    /// isolado; compatível com Swift 5.9 (sem `nonisolated(unsafe)`, 5.10+).
    let observeTask = ObservationTask()

    public init(profile: ExportProfile = .reels,
                queue: ExportQueue,
                destination: DestinationAccess,
                preferences: Preferences,
                folderPicker: FolderPicking,
                filePicker: VideoFilePicking,
                finder: FinderOpening,
                speechTranscriber: SpeechTranscribing = OnDeviceSpeechAnalyzer(),
                now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.profile = profile
        self.inspector = AssetInspector(profile: profile)
        self.queue = queue
        self.destination = destination
        self.preferences = preferences
        self.folderPicker = folderPicker
        self.filePicker = filePicker
        self.finder = finder
        self.speechTranscriber = speechTranscriber
        self.now = now
        self.estimator = RemainingTimeEstimator(profile: profile)
        self._clipDuration = Published(initialValue: preferences.defaultClipDuration)
        self._reelCount = Published(initialValue: preferences.defaultReelCount)
        self._mode = Published(initialValue: preferences.defaultReframeMode)
        self._webcamCutout = Published(initialValue: preferences.defaultWebcamCutout)
        refreshDestination()
        observeQueue()
    }

    // MARK: Derivados

    public var segments: [ClipSegment] {
        guard validatedInput != nil else { return [] }
        if isManualSelectionActive {
            return manualSegments.enumerated().map {
                ClipSegment(index: $0.offset,
                            frameStart: $0.element.frameStart,
                            frameCount: $0.element.frameCount)
            }
        }
        guard reelCount <= maximumAvailableReelCount else { return [] }
        let frameCount = clipDuration * profile.framesPerSecond
        if let suggestedSegments, !suggestedSegments.isEmpty {
            return suggestedSegments.enumerated()
                .filter { selectedSuggestedIndices.contains($0.offset) }
                .prefix(reelCount)
                .enumerated()
                .map { ClipSegment(index: $0.offset,
                                   frameStart: $0.element.element.frameStart,
                                   frameCount: $0.element.element.frameCount) }
        }
        return (0..<reelCount).map {
            ClipSegment(index: $0, frameStart: $0 * frameCount, frameCount: frameCount)
        }
    }

    public var maximumAvailableReelCount: Int {
        guard let input = validatedInput else { return 0 }
        let framesPerReel = clipDuration * profile.framesPerSecond
        guard framesPerReel > 0 else { return 0 }
        return input.totalFrames / framesPerReel
    }

    public var reelDurationError: String? {
        guard !isManualSelectionActive else { return nil }
        guard manualSegments.isEmpty else { return nil }
        guard let input = validatedInput, reelCount > maximumAvailableReelCount else { return nil }
        let requestedSeconds = Double(reelCount) * Double(clipDuration)
        let availableSeconds = Double(input.totalFrames) / Double(profile.framesPerSecond)
        return "A seleção exige \(Self.formatDuration(requestedSeconds)), mas o vídeo tem \(Self.formatDuration(availableSeconds)). Reduza a quantidade ou a duração dos Reels."
    }

    public var podeExportar: Bool {
        validatedInput != nil && reelDurationError == nil && !segments.isEmpty
            && !isExporting && !isInspecting
    }

    public var speechAnalysisElapsedText: String {
        guard let speechAnalysisStartedAt else { return "0 s" }
        return Self.formatEstimate(max(0, now() - speechAnalysisStartedAt))
    }

    public var speechAnalysisRemainingText: String? {
        guard speechAnalysisProgress >= 0.02,
              let speechAnalysisStartedAt else { return nil }
        let elapsed = max(0, now() - speechAnalysisStartedAt)
        let remaining = elapsed * (1 - speechAnalysisProgress) / speechAnalysisProgress
        guard remaining.isFinite else { return nil }
        return Self.formatEstimate(remaining)
    }

    public var terminou: Bool {
        !isExporting && !clips.isEmpty && clips.allSatisfy { $0.state.isFinished }
    }

    public var algumPronto: Bool {
        clips.contains { if case .pronto = $0.state { return true } else { return false } }
    }

    // MARK: Ações

    public func escolherVideo() async {
        guard !isExporting, !isInspecting, !isAnalyzingSpeech,
              let url = await filePicker.pickVideo() else { return }
        await selecionarArquivo(url)
    }

    /// Valida o arquivo (6.1). A pasta de destino NÃO muda com o vídeo novo.
    public func selecionarArquivo(_ url: URL) async {
        guard !isExporting, !isAnalyzingSpeech else { return }
        isInspecting = true
        defer { isInspecting = false }
        selectedFileName = url.lastPathComponent
        inputErrorMessage = nil
        spaceMessage = nil
        generalError = nil
        validatedInput = nil
        suggestedSegments = nil
        selectedSuggestedIndices = []
        manualSegments = []
        isManualSelectionActive = false
        manualSelectionError = nil
        transcriptWords = nil
        do {
            validatedInput = try await inspector.validate(url: url)
            let duration = Double(validatedInput?.totalFrames ?? 0) / Double(profile.framesPerSecond)
            manualSelectionStartSeconds = 0
            manualSelectionEndSeconds = min(duration, max(Double(profile.minClipDuration), Double(clipDuration)))
        } catch let error as InputError {
            inputErrorMessage = error.errorDescription
        } catch {
            inputErrorMessage = InputError.semFaixaDeVideo.errorDescription
        }
    }

    /// "Alterar pasta…": abre o painel de pasta a qualquer momento.
    public func alterarPasta() async {
        let start: URL?
        if case let .autorizada(current) = destination.currentDestination() {
            start = current
        } else {
            start = validatedInput?.url.deletingLastPathComponent()
        }
        guard let picked = await folderPicker.pickFolder(startingAt: start) else { return }
        do {
            try destination.setDestination(picked)
            generalError = nil
        } catch {
            generalError = (error as? LocalizedError)?.errorDescription
                ?? "Não foi possível guardar acesso à pasta: \(error.localizedDescription)"
        }
        refreshDestination()
    }

    public func exportar() async {
        guard podeExportar, let input = validatedInput else { return }
        let selectedSegments = segments
        spaceMessage = nil
        generalError = nil

        guard let folder = await authorizedFolder(videoFolder: input.url.deletingLastPathComponent()),
              let bookmark = destination.currentBookmarkData else { return }

        let request = ExportRequest(source: input.url,
                                    originalBaseName: input.originalBaseName,
                                    segments: selectedSegments,
                                    mode: mode,
                                    webcamCutout: webcamCutout,
                                    captionSettings: .default,
                                    captionCues: [],
                                    destinationFolder: folder,
                                    folderBookmark: bookmark,
                                    sourcePixelArea: input.facts.encodedPixelArea)
        lastDestination = folder
        lastSource = input.url
        isExporting = true
        estimator.reset()
        remainingTimeText = nil
        defer { isExporting = false }
        do {
            // 6.7: origem e destino com acesso aberto durante toda a fila.
            try await destination.withExportAccess(folder: folder, source: input.url) {
                try await queue.run(request)
            }
        } catch {
            handle(error)
        }
    }

    public func analisarMelhoresTrechos() async {
        guard let input = validatedInput, !isManualSelectionActive, manualSegments.isEmpty,
              !isExporting, !isAnalyzingSpeech else { return }
        generalError = nil
        do {
            let words = try await loadTranscript(for: input)
            let suggestions = try HighlightSuggester.suggest(
                words: words,
                totalFrames: input.totalFrames,
                clipDurationSeconds: clipDuration,
                numberOfClips: reelCount,
                profile: profile)
            guard !isManualSelectionActive, manualSegments.isEmpty else { return }
            suggestedSegments = suggestions
            selectedSuggestedIndices = Set(suggestions.indices)
            manualSelectionError = nil
        } catch {
            handle(error)
        }
    }

    public func escolherTrechosManualmente() {
        guard !isExporting else { return }
        isManualSelectionActive = true
        manualSegments = []
        suggestedSegments = nil
        selectedSuggestedIndices = []
        manualSelectionError = nil
    }

    public func usarSugestoesAutomaticas() {
        guard !isExporting else { return }
        isManualSelectionActive = false
        manualSegments = []
        manualSelectionError = nil
    }

    public func setManualSelectionRange(start: Double? = nil, end: Double? = nil) {
        guard let input = validatedInput else { return }
        let totalSeconds = Double(input.totalFrames) / Double(profile.framesPerSecond)
        let minimum = Double(profile.minClipDuration)
        let maximum = Double(profile.maxClipDuration)
        let latestStart = max(0, totalSeconds - minimum)
        let nextStart = min(max(start ?? manualSelectionStartSeconds, 0), latestStart)
        let latestEnd = min(totalSeconds, nextStart + maximum)
        let nextEnd = min(max(end ?? manualSelectionEndSeconds, nextStart + minimum), latestEnd)
        manualSelectionStartSeconds = nextStart
        manualSelectionEndSeconds = nextEnd
        manualSelectionError = nil
    }

    public func addManualSegment() {
        guard let input = validatedInput else { return }
        let start = Int((manualSelectionStartSeconds * Double(profile.framesPerSecond)).rounded())
        let end = Int((manualSelectionEndSeconds * Double(profile.framesPerSecond)).rounded())
        let frameCount = end - start
        let duration = Double(frameCount) / Double(profile.framesPerSecond)
        guard profile.clipDurationRange.contains(Int(duration.rounded())),
              frameCount > 0, start >= 0, end <= input.totalFrames else {
            manualSelectionError = "Escolha um trecho entre \(profile.minClipDuration) e \(profile.maxClipDuration) segundos."
            return
        }
        manualSegments.append(ClipSegment(index: manualSegments.count,
                                         frameStart: start,
                                         frameCount: frameCount))
        isManualSelectionActive = true
        reelCount = manualSegments.count
        suggestedSegments = nil
        selectedSuggestedIndices = []
        manualSelectionError = nil
    }

    public func removeManualSegment(at index: Int) {
        guard manualSegments.indices.contains(index) else { return }
        manualSegments.remove(at: index)
        manualSegments = manualSegments.enumerated().map {
            ClipSegment(index: $0.offset, frameStart: $0.element.frameStart, frameCount: $0.element.frameCount)
        }
        reelCount = max(1, manualSegments.count)
        manualSelectionError = nil
    }

    public func clearManualSegments() {
        manualSegments = []
        reelCount = 1
        manualSelectionError = nil
    }

    public var manualSelectionStartRange: ClosedRange<Double> {
        let total = Double(validatedInput?.totalFrames ?? 0) / Double(profile.framesPerSecond)
        return 0...max(0, total - Double(profile.minClipDuration))
    }

    public var manualSelectionEndRange: ClosedRange<Double> {
        let total = Double(validatedInput?.totalFrames ?? 0) / Double(profile.framesPerSecond)
        let lower = min(total, manualSelectionStartSeconds + Double(profile.minClipDuration))
        let upper = max(lower, min(total, manualSelectionStartSeconds + Double(profile.maxClipDuration)))
        return lower...upper
    }

    public var canAddManualSegment: Bool {
        let duration = manualSelectionEndSeconds - manualSelectionStartSeconds
        return validatedInput != nil
            && profile.clipDurationRange.contains(Int(duration.rounded()))
    }

    public func setSuggestionSelected(_ index: Int, selected: Bool) {
        guard suggestedSegments?.indices.contains(index) == true else { return }
        if selected {
            selectedSuggestedIndices.insert(index)
        } else {
            selectedSuggestedIndices.remove(index)
        }
    }

    public func cancelar() {
        let queue = self.queue
        Task { await queue.cancelAll() }
    }

    public func tentarDeNovo(_ id: Int) async {
        guard !isExporting, let folder = lastDestination else { return }
        generalError = nil
        isExporting = true
        estimator.reset()
        remainingTimeText = nil
        defer { isExporting = false }
        do {
            try await destination.withExportAccess(folder: folder, source: lastSource) {
                try await queue.retry(id)
            }
        } catch {
            handle(error)
        }
    }

    public func abrirNoFinder() {
        guard let folder = lastDestination else { return }
        finder.revealFolder(folder)
    }

    // MARK: Auxiliares

    private static func formatDuration(_ duration: Double) -> String {
        guard duration.isFinite, duration < Double(Int.max) else { return "duração muito longa" }
        let totalSeconds = Int(duration.rounded(.down))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return minutes > 0 ? "\(minutes) min \(seconds) s" : "\(seconds) s"
    }

    private static func formatEstimate(_ duration: Double) -> String {
        let totalSeconds = max(0, Int(duration.rounded(.up)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min \(seconds) s" }
        return "\(seconds) s"
    }

    private func loadTranscript(for input: ValidatedInput) async throws -> [TranscriptWord] {
        if let transcriptWords { return transcriptWords }
        isAnalyzingSpeech = true
        speechAnalysisProgress = 0
        let requestID = UUID()
        speechAnalysisID = requestID
        speechAnalysisStartedAt = now()
        defer {
            if speechAnalysisID == requestID {
                isAnalyzingSpeech = false
                speechAnalysisStartedAt = nil
            }
        }
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                self?.updateSpeechAnalysisProgress(value, requestID: requestID)
            }
        }
        let words: [TranscriptWord]
        if let reporting = speechTranscriber as? any SpeechProgressReportingTranscriber {
            words = try await reporting.transcribe(url: input.url,
                                                   localeIdentifier: "pt-BR",
                                                   progress: progress)
        } else {
            words = try await speechTranscriber.transcribe(url: input.url, localeIdentifier: "pt-BR")
            updateSpeechAnalysisProgress(1, requestID: requestID)
        }
        transcriptWords = words
        return words
    }

    private func updateSpeechAnalysisProgress(_ value: Double, requestID: UUID) {
        guard speechAnalysisID == requestID, isAnalyzingSpeech, value.isFinite else { return }
        speechAnalysisProgress = min(1, max(speechAnalysisProgress, value))
    }

    /// Pasta autorizada; na primeira vez ou se a autorização não for válida,
    /// abre o painel de PASTA já apontando para a pasta do vídeo atual.
    private func authorizedFolder(videoFolder: URL) async -> URL? {
        if case let .autorizada(url) = destination.currentDestination() { return url }
        guard let picked = await folderPicker.pickFolder(startingAt: videoFolder) else { return nil }
        do {
            try destination.setDestination(picked)
        } catch {
            generalError = (error as? LocalizedError)?.errorDescription
                ?? "Não foi possível guardar acesso à pasta: \(error.localizedDescription)"
            return nil
        }
        refreshDestination()
        guard case let .autorizada(url) = destination.currentDestination() else {
            generalError = DestinationError.pastaNaoAutorizada.errorDescription
            return nil
        }
        return url
    }

    private func handle(_ error: Error) {
        switch error {
        case let queueError as ExportQueueError:
            if case .espacoInsuficiente = queueError {
                spaceMessage = queueError.errorDescription
            } else {
                generalError = queueError.errorDescription
            }
        case let destinationError as DestinationError:
            generalError = destinationError.errorDescription
            refreshDestination()
        case let localized as LocalizedError where localized.errorDescription != nil:
            generalError = localized.errorDescription
        default:
            generalError = "Não foi possível exportar (código \((error as NSError).code))."
        }
    }

    private func refreshDestination() {
        if case let .autorizada(url) = destination.currentDestination() {
            destinationName = url.lastPathComponent
        } else {
            destinationName = nil
        }
    }

    private func observeQueue() {
        let queue = self.queue
        observeTask.replace(with: Task { [weak self] in
            for await snapshot in await queue.updates() {
                guard let self else { return }
                self.apply(snapshot)
            }
        })
    }

    deinit {
        // Encerra o `for await` sobre as atualizações da fila: sem isso a Task
        // continuaria inscrita na fila até o próximo snapshot.
        observeTask.cancel()
    }

    /// Aplica um snapshot da fila e atualiza o tempo restante (6.7).
    func apply(_ snapshot: QueueSnapshot) {
        clips = snapshot.clips
        overallProgress = snapshot.overallProgress
        guard snapshot.isRunning else {
            estimator.reset()
            remainingTimeText = nil
            return
        }
        estimator.add(time: now(), doneFrames: snapshot.doneFrames, remainingFrames: snapshot.remainingFrames)
        remainingTimeText = estimator.remainingSeconds.map(RemainingTimeEstimator.format(seconds:))
    }
}

/// Task de observação acessível de qualquer contexto (inclusive `deinit`).
final class ObservationTask: @unchecked Sendable {
    // @unchecked: o único estado mutável é protegido por `lock`.
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    /// Substitui (e cancela) a observação anterior.
    func replace(with newTask: Task<Void, Never>) {
        lock.lock()
        let old = task
        task = newTask
        lock.unlock()
        old?.cancel()
    }

    func cancel() {
        lock.lock()
        let current = task
        task = nil
        lock.unlock()
        current?.cancel()
    }

    /// Task atual (testes: verificar o cancelamento no `deinit`).
    var current: Task<Void, Never>? {
        lock.lock(); defer { lock.unlock() }
        return task
    }
}
