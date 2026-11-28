import Foundation
import CoreMedia
import CoreVideo
import Darwin
import XCTest
@testable import CortadorReelsCore
@testable import CortadorReelsViewModels

// Dublês da fatia 1.1 (IDEIA.md v8, 6.7). Nenhum usa vídeo real nem segredo.

// MARK: - Acessibilidade de origem/destino

/// Tudo acessível, exceto os caminhos marcados como indisponíveis.
final class StubAvailability: ResourceAvailability, @unchecked Sendable {
    private let lock = NSLock()
    private var unavailable: Set<String> = []

    func markUnavailable(_ url: URL) {
        lock.lock(); unavailable.insert(url.standardizedFileURL.path); lock.unlock()
    }

    func isAvailable(_ url: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !unavailable.contains(url.standardizedFileURL.path)
    }
}

// MARK: - Estado térmico

final class StubThermalState: ThermalStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: ProcessInfo.ThermalState

    init(_ state: ProcessInfo.ThermalState = .nominal) {
        _state = state
    }

    var thermalState: ProcessInfo.ThermalState {
        get { lock.lock(); defer { lock.unlock() }; return _state }
        set { lock.lock(); _state = newValue; lock.unlock() }
    }
}

// MARK: - Atividade do sistema

/// Conta begin/end sem chamar ProcessInfo.
final class CountingActivity: ActivityControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _begins = 0
    private var _ends = 0

    var begins: Int { lock.lock(); defer { lock.unlock() }; return _begins }
    var ends: Int { lock.lock(); defer { lock.unlock() }; return _ends }

    func begin(reason: String) -> ActivityToken {
        lock.lock(); _begins += 1; lock.unlock()
        return ActivityToken(handle: nil)
    }

    func end(_ token: ActivityToken) {
        lock.lock(); _ends += 1; lock.unlock()
    }
}

// MARK: - Exportador de corpo livre

/// Exportador cujo comportamento é uma closure (cria parcial, lança, espera…).
struct ClosureClipExporter: ClipExporting {
    let recorder = CallRecorder()
    let body: @Sendable (ClipSegment, URL, @escaping @Sendable (Double) -> Void) async throws -> Void
    let onRequest: @Sendable (CaptionSettings, [CaptionCue]) -> Void

    init(_ body: @escaping @Sendable (ClipSegment, URL, @escaping @Sendable (Double) -> Void) async throws -> Void,
         onRequest: @escaping @Sendable (CaptionSettings, [CaptionCue]) -> Void = { _, _ in }) {
        self.body = body
        self.onRequest = onRequest
    }

    func export(source: URL, segment: ClipSegment, mode: ReframeMode,
                webcamCutout: WebcamCutout,
                captionSettings: CaptionSettings, captionCues: [CaptionCue],
                to partialURL: URL,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        recorder.record(segment.index)
        onRequest(captionSettings, captionCues)
        try await body(segment, partialURL, progress)
    }
}

final class CaptionRequestCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var _settings: CaptionSettings?
    private var _cues: [CaptionCue]?

    var result: (CaptionSettings?, [CaptionCue]?) {
        lock.lock(); defer { lock.unlock() }
        return (_settings, _cues)
    }

    func record(settings: CaptionSettings, cues: [CaptionCue]) {
        lock.lock()
        _settings = settings
        _cues = cues
        lock.unlock()
    }
}

/// Mede quantos clipes rodam ao mesmo tempo (critério 29).
final class ConcurrencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var running: Set<Int> = []
    private var _maxObserved = 0
    /// Maior número de clipes simultâneos observado durante a vida de cada clipe.
    private var _overlap: [Int: Int] = [:]

    func start(_ id: Int) {
        lock.lock()
        running.insert(id)
        _maxObserved = max(_maxObserved, running.count)
        for r in running { _overlap[r] = max(_overlap[r] ?? 0, running.count) }
        lock.unlock()
    }

    func finish(_ id: Int) {
        lock.lock(); running.remove(id); lock.unlock()
    }

    var maxObserved: Int { lock.lock(); defer { lock.unlock() }; return _maxObserved }
    func overlap(_ id: Int) -> Int { lock.lock(); defer { lock.unlock() }; return _overlap[id] ?? 0 }
}

// MARK: - Bookmarks com contagem de acesso

/// Bookmarks por caminho (como PathBookmarkCoding) que contam start/stop por URL.
final class CountingBookmarkCoding: BookmarkCoding, @unchecked Sendable {
    private let base = PathBookmarkCoding()
    private let lock = NSLock()
    private var starts: [String: Int] = [:]
    private var stops: [String: Int] = [:]

    func makeBookmark(for url: URL) throws -> Data { try base.makeBookmark(for: url) }
    func resolveBookmark(_ data: Data) throws -> ResolvedBookmark { try base.resolveBookmark(data) }

    func startAccessing(_ url: URL) -> Bool {
        lock.lock(); starts[key(url), default: 0] += 1; lock.unlock()
        return true
    }

    func stopAccessing(_ url: URL) {
        lock.lock(); stops[key(url), default: 0] += 1; lock.unlock()
    }

    func startCount(_ url: URL) -> Int { lock.lock(); defer { lock.unlock() }; return starts[key(url)] ?? 0 }
    func stopCount(_ url: URL) -> Int { lock.lock(); defer { lock.unlock() }; return stops[key(url)] ?? 0 }
    /// Acessos abertos no momento (start − stop).
    func openCount(_ url: URL) -> Int { startCount(url) - stopCount(url) }

    private func key(_ url: URL) -> String { url.standardizedFileURL.path }
}

// MARK: - View model (critério 15, N2)

@MainActor
final class StubFolderPicker: FolderPicking {
    private(set) var calls = 0
    let answer: URL?
    init(answer: URL?) { self.answer = answer }
    func pickFolder(startingAt: URL?) async -> URL? {
        calls += 1
        return answer
    }
}

@MainActor
final class StubVideoPicker: VideoFilePicking {
    func pickVideo() async -> URL? { nil }
}

@MainActor
final class StubFinder: FinderOpening {
    private(set) var revealed: [URL] = []
    func revealFolder(_ url: URL) { revealed.append(url) }
}

final class StubSpeechTranscriber: SpeechTranscribing, @unchecked Sendable {
    let words: [TranscriptWord]
    private let lock = NSLock()
    private var _callCount = 0

    init(words: [TranscriptWord]) {
        self.words = words
    }

    var callCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _callCount
    }

    func transcribe(url: URL, localeIdentifier: String) async throws -> [TranscriptWord] {
        recordCall()
        return words
    }

    private func recordCall() {
        lock.lock(); _callCount += 1; lock.unlock()
    }
}

/// ExportViewModel real sobre a fila do harness, com a pasta do harness já
/// autorizada e dublês de painel e Finder.
@MainActor
struct ViewModelEnvironment {
    let viewModel: ExportViewModel
    let folderPicker: StubFolderPicker
    let bookmarks: CountingBookmarkCoding

    init(harness h: QueueHarness, authorizeFolder: Bool = true,
         speechTranscriber: SpeechTranscribing = OnDeviceSpeechAnalyzer(),
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        bookmarks = CountingBookmarkCoding()
        let destination = DestinationAccess(preferences: h.preferences, bookmarks: bookmarks)
        if authorizeFolder { try destination.setDestination(h.folder) }
        folderPicker = StubFolderPicker(answer: h.folder)
        viewModel = ExportViewModel(queue: h.queue,
                                    destination: destination,
                                    preferences: h.preferences,
                                    folderPicker: folderPicker,
                                    filePicker: StubVideoPicker(),
                                    finder: StubFinder(),
                                    speechTranscriber: speechTranscriber,
                                    now: now)
    }
}

// MARK: - Amostras sintéticas para o alimentador (critério 33)

/// Fonte que entrega `available` quadros 1/30 s e depois nil; conta os pedidos.
final class FakeSampleSource: VideoSampleSource, @unchecked Sendable {
    private let available: Int
    private let width: Int
    private let height: Int
    private(set) var pulled = 0

    init(available: Int, width: Int = 16, height: Int = 16) {
        self.available = available
        self.width = width
        self.height = height
    }

    func copyNextSampleBuffer() -> CMSampleBuffer? {
        guard pulled < available else { return nil }
        defer { pulled += 1 }
        return SyntheticSamples.video(width: width, height: height,
                                      pts: CMTime(value: CMTimeValue(pulled), timescale: 30))
    }
}

/// Aceita todos os pixel buffers e conta.
final class CountingSink: PixelBufferSink, @unchecked Sendable {
    private(set) var appended: [CMTime] = []
    func append(_ pixelBuffer: CVPixelBuffer, withPresentationTime presentationTime: CMTime) -> Bool {
        appended.append(presentationTime)
        return true
    }
}

enum SyntheticSamples {
    /// CMSampleBuffer de vídeo com um pixel buffer BGRA pequeno.
    static func video(width: Int, height: Int, pts: CMTime) -> CMSampleBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
        guard let pb else { return nil }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                     imageBuffer: pb,
                                                     formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                 imageBuffer: pb,
                                                 formatDescription: format,
                                                 sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        return sample
    }
}

// MARK: - Memória residente (critério 28)

enum ResidentMemory {
    /// Memória residente atual do processo, em bytes (mach_task_basic_info).
    static func current() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : nil
    }
}

// MARK: - Tempo limite

struct TimedOut: Error, CustomStringConvertible {
    let seconds: Double
    var description: String { "Tempo limite de \(seconds) s esgotado (a fila travou?)" }
}

/// Executa `body` e falha com `TimedOut` se passar de `seconds` (o corpo é cancelado).
func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TimedOut(seconds: seconds)
        }
        guard let first = try await group.next() else { throw TimedOut(seconds: seconds) }
        group.cancelAll()
        return first
    }
}
