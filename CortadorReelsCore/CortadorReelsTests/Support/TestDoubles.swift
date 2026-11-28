import Foundation
import XCTest
@testable import CortadorReelsCore

// MARK: - Diretório temporário

/// Diretório em temporaryDirectory/CortadorReelsTests/UUID, removido no tearDown.
/// Nada é gerado fora do diretório temporário (pasta OneDrive corporativa).
final class TempDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CortadorReelsTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func subdirectory(_ name: String) throws -> URL {
        let sub = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        return sub
    }

    func remove() {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            XCTFail("Falha ao limpar diretório temporário: \(error)")
        }
    }
}

// MARK: - UserDefaults injetável

enum TestDefaults {
    /// Suíte isolada; chame `destroy` no tearDown.
    static func make() -> (defaults: UserDefaults, suiteName: String) {
        let name = "CortadorReelsTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            fatalError("Não foi possível criar a suíte de UserDefaults de teste")
        }
        return (defaults, name)
    }

    static func destroy(_ defaults: UserDefaults, suiteName: String) {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

// MARK: - Bookmarks (swift test roda sem sandbox)

/// "Bookmark" determinístico com o caminho; o comportamento real de
/// security scope só é exercitado na homologação manual (10.8).
struct PathBookmarkCoding: BookmarkCoding {
    struct Invalid: Error {}

    func makeBookmark(for url: URL) throws -> Data {
        Data(url.standardizedFileURL.path.utf8)
    }

    func resolveBookmark(_ data: Data) throws -> ResolvedBookmark {
        guard let path = String(data: data, encoding: .utf8), !path.isEmpty else { throw Invalid() }
        return ResolvedBookmark(url: URL(fileURLWithPath: path, isDirectory: true), isStale: false)
    }

    func startAccessing(_ url: URL) -> Bool { true }
    func stopAccessing(_ url: URL) {}
}

final class ScopeCheckingBookmarkCoding: BookmarkCoding, @unchecked Sendable {
    private let lock = NSLock()
    private let base = PathBookmarkCoding()
    private let accessAvailable: Bool
    private var activePaths: Set<String> = []
    private var _bookmarkCreatedWithAccess = false
    private var _startCount = 0
    private var _stopCount = 0

    init(accessAvailable: Bool = true) {
        self.accessAvailable = accessAvailable
    }

    var bookmarkCreatedWithAccess: Bool {
        lock.lock(); defer { lock.unlock() }
        return _bookmarkCreatedWithAccess
    }

    var startCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _startCount
    }

    var stopCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _stopCount
    }

    func makeBookmark(for url: URL) throws -> Data {
        lock.lock()
        _bookmarkCreatedWithAccess = activePaths.contains(url.standardizedFileURL.path)
        lock.unlock()
        return try base.makeBookmark(for: url)
    }

    func resolveBookmark(_ data: Data) throws -> ResolvedBookmark {
        try base.resolveBookmark(data)
    }

    func startAccessing(_ url: URL) -> Bool {
        lock.lock()
        if accessAvailable {
            activePaths.insert(url.standardizedFileURL.path)
        }
        _startCount += 1
        lock.unlock()
        return accessAvailable
    }

    func stopAccessing(_ url: URL) {
        lock.lock()
        activePaths.remove(url.standardizedFileURL.path)
        _stopCount += 1
        lock.unlock()
    }
}

// MARK: - Volumes

final class StubVolumeInspector: VolumeInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _capacity: Int64
    private var _mounted: Bool
    let volume = URL(fileURLWithPath: "/Volumes/CortadorReelsTeste", isDirectory: true)

    init(capacity: Int64 = Int64.max / 2, mounted: Bool = true) {
        _capacity = capacity
        _mounted = mounted
    }

    var capacity: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return _capacity }
        set { lock.lock(); _capacity = newValue; lock.unlock() }
    }

    var mounted: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _mounted }
        set { lock.lock(); _mounted = newValue; lock.unlock() }
    }

    func availableCapacityForImportantUsage(at url: URL) throws -> Int64 { capacity }
    func volumeURL(containing url: URL) -> URL? { volume }
    func isVolumeMounted(_ volumeURL: URL) -> Bool { mounted }
}

/// Volume que o sistema "não consegue determinar" (volumeURL = nil); só os
/// caminhos em `mountedPaths` contam como montados.
struct UndeterminedVolumeInspector: VolumeInspecting {
    let mountedPaths: Set<String>

    func availableCapacityForImportantUsage(at url: URL) throws -> Int64 { Int64.max / 2 }
    func volumeURL(containing url: URL) -> URL? { nil }
    func isVolumeMounted(_ volumeURL: URL) -> Bool { mountedPaths.contains(volumeURL.standardizedFileURL.path) }
}

// MARK: - Parada da gravação (WriteControl)

/// Conta as chamadas de cancelReading / cancelWriting feitas pelo WriteControl.
final class StopRecorder: WriteStopping, @unchecked Sendable {
    private let lock = NSLock()
    private var _reads = 0
    private var _writes = 0

    func stopReading() { lock.lock(); _reads += 1; lock.unlock() }
    func stopWriting() { lock.lock(); _writes += 1; lock.unlock() }
    var reads: Int { lock.lock(); defer { lock.unlock() }; return _reads }
    var writes: Int { lock.lock(); defer { lock.unlock() }; return _writes }
}

/// Simula uma bomba esperando um requestMediaDataWhenReady que nunca vem:
/// só termina se o WriteControl retomar a continuação.
func waitForPumpResume(_ control: WriteControl) async -> Error? {
    do {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            control.register(ResumeOnce(c))
        }
        return nil
    } catch {
        return error
    }
}

// MARK: - Renomeação

/// Simula `renamex_np` retornando ENOTSUP (volume sem suporte) ou outro errno.
struct StubRenamer: FileRenaming {
    enum Mode: Sendable { case enotsup, failure(POSIXErrorCode) }
    let mode: Mode

    func renameExclusive(from source: URL, to destination: URL) throws {
        switch mode {
        case .enotsup: throw POSIXError(.ENOTSUP)
        case .failure(let code): throw POSIXError(code)
        }
    }
}

// MARK: - Exportadores falsos

final class CallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _indices: [Int] = []

    func record(_ index: Int) { lock.lock(); _indices.append(index); lock.unlock() }
    var indices: [Int] { lock.lock(); defer { lock.unlock() }; return _indices }
}

/// Cria o parcial com conteúdo e retorna sucesso.
struct WritingClipExporter: ClipExporting {
    let recorder = CallRecorder()

    func export(source: URL, segment: ClipSegment, mode: ReframeMode,
                webcamCutout: WebcamCutout,
                captionSettings: CaptionSettings, captionCues: [CaptionCue],
                to partialURL: URL,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        recorder.record(segment.index)
        try Data("clipe \(segment.index)".utf8).write(to: partialURL)
        progress(1)
    }
}

/// Cria o parcial e depois FALHA no índice escolhido (critério 20).
struct FailingClipExporter: ClipExporting {
    struct Simulated: Error {}
    let failIndex: Int

    func export(source: URL, segment: ClipSegment, mode: ReframeMode,
                webcamCutout: WebcamCutout,
                captionSettings: CaptionSettings, captionCues: [CaptionCue],
                to partialURL: URL,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        try Data("parcial \(segment.index)".utf8).write(to: partialURL)
        progress(0.5)
        if segment.index == failIndex { throw Simulated() }
        progress(1)
    }
}

/// Conclui o 1º clipe; no 2º e 3º cria o parcial e espera até o cancelamento (critério 21).
struct BlockingClipExporter: ClipExporting {
    func export(source: URL, segment: ClipSegment, mode: ReframeMode,
                webcamCutout: WebcamCutout,
                captionSettings: CaptionSettings, captionCues: [CaptionCue],
                to partialURL: URL,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        try Data("parcial \(segment.index)".utf8).write(to: partialURL)
        if segment.index == 0 {
            progress(1)
            return
        }
        while true {
            // Task.sleep lança CancellationError quando a Task é cancelada.
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

// MARK: - Ambiente da fila

/// Monta Preferences (suíte isolada), PartialRegistry, ExportQueue e pasta de destino.
final class QueueHarness {
    let temp: TempDirectory
    let folder: URL
    let defaults: UserDefaults
    let suiteName: String
    let preferences: Preferences
    let volumes: StubVolumeInspector
    let bookmarks = PathBookmarkCoding()
    let registry: PartialRegistry
    let queue: ExportQueue
    let folderBookmark: Data
    /// Dublês da fatia 1.1 (6.7). Por padrão: tudo acessível, estado térmico
    /// nominal e atividade apenas contada (nada de beginActivity real).
    let availability: StubAvailability
    let thermal: StubThermalState
    let activity: CountingActivity

    init(exporter: any ClipExporting = ClipExporter(),
         renamer: FileRenaming = DarwinExclusiveRenamer(),
         capacity: Int64 = Int64.max / 2,
         volumes: StubVolumeInspector? = nil,
         maxConcurrent: Int? = nil,
         availability: StubAvailability = StubAvailability(),
         thermal: StubThermalState = StubThermalState(),
         activity: CountingActivity = CountingActivity()) throws {
        temp = try TempDirectory()
        folder = try temp.subdirectory("destino")
        let made = TestDefaults.make()
        defaults = made.defaults
        suiteName = made.suiteName
        preferences = Preferences(defaults: defaults)
        self.volumes = volumes ?? StubVolumeInspector(capacity: capacity)
        self.availability = availability
        self.thermal = thermal
        self.activity = activity
        registry = PartialRegistry(preferences: preferences, bookmarks: bookmarks, volumes: self.volumes)
        queue = ExportQueue(exporter: exporter, registry: registry, renamer: renamer, volumes: self.volumes,
                            maxConcurrent: maxConcurrent, activity: activity, thermal: thermal,
                            availability: availability)
        folderBookmark = try bookmarks.makeBookmark(for: folder)
    }

    /// Origem padrão dos pedidos (não precisa existir: a acessibilidade é o dublê).
    var defaultSource: URL { temp.url.appendingPathComponent("origem.mov") }

    func request(source: URL? = nil, segments: [ClipSegment], mode: ReframeMode = .corteCentral,
                 webcamCutout: WebcamCutout = .default,
                 baseName: String = "video", pixelArea: Int? = nil) -> ExportRequest {
        ExportRequest(source: source ?? defaultSource,
                      originalBaseName: baseName,
                      segments: segments,
                      mode: mode,
                      webcamCutout: webcamCutout,
                      destinationFolder: folder,
                      folderBookmark: folderBookmark,
                      sourcePixelArea: pixelArea)
    }

    func partialsInFolder() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { OutputNaming.isPartialFileName($0) }
    }

    func filesInFolder() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func tearDown() {
        TestDefaults.destroy(defaults, suiteName: suiteName)
        temp.remove()
    }
}

// MARK: - Espera

/// Espera até a condição ser verdadeira (polling), ou falha por tempo esgotado.
func waitUntil(timeout: TimeInterval = 30,
               file: StaticString = #filePath, line: UInt = #line,
               _ condition: () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTFail("Tempo esgotado esperando a condição", file: file, line: line)
}

// MARK: - Exportação real ponta a ponta

struct ClipNotReady: Error, CustomStringConvertible {
    let index: Int
    let state: String
    var description: String { "Clipe \(index) terminou em \(state)" }
}

/// Valida a entrada (AssetInspector), segmenta e exporta pela ExportQueue com
/// o ClipExporter real. Retorna as URLs finais na ordem dos clipes.
enum RealExport {
    static func run(source: URL, clipSeconds: Int, mode: ReframeMode,
                    webcamCutout: WebcamCutout = .default,
                    harness: QueueHarness) async throws -> [URL] {
        let input = try await AssetInspector().validate(url: source)
        let segments = try Segmenter().segments(totalFrames: input.totalFrames, clipDurationSeconds: clipSeconds)
        try await harness.queue.run(harness.request(source: source, segments: segments, mode: mode,
                                                    webcamCutout: webcamCutout,
                                                    baseName: input.originalBaseName,
                                                    pixelArea: input.facts.encodedPixelArea))
        let snapshot = await harness.queue.snapshot()
        return try snapshot.clips.map { job in
            guard case let .pronto(url) = job.state else {
                if case let .falhou(message) = job.state { throw ClipNotReady(index: job.id, state: "falhou: \(message)") }
                throw ClipNotReady(index: job.id, state: job.state.titulo)
            }
            return url
        }
    }

    /// Exporta e devolve o único (ou primeiro) clipe.
    static func single(source: URL, clipSeconds: Int = 60, mode: ReframeMode,
                       webcamCutout: WebcamCutout = .default,
                       harness: QueueHarness) async throws -> URL {
        let clips = try await run(source: source, clipSeconds: clipSeconds, mode: mode,
                                  webcamCutout: webcamCutout, harness: harness)
        guard let first = clips.first else { throw ClipNotReady(index: 0, state: "nenhum clipe") }
        return first
    }
}

func clipSegments(count: Int, framesEach: Int) -> [ClipSegment] {
    (0..<count).map { ClipSegment(index: $0, frameStart: $0 * framesEach, frameCount: framesEach) }
}
