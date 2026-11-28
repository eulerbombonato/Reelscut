import XCTest
@testable import CortadorReelsCore

/// Critério 28 (fatia 1.1, 6.7): memória constante numa exportação longa.
/// Opcional — só roda com CORTADOR_STRESS=1 (gera um vídeo de 30 min e
/// exporta 10 clipes; leva vários minutos e ocupa ~1 GB em $TMPDIR):
///     CORTADOR_STRESS=1 swift test -c release --filter StressTests
final class StressTests: XCTestCase {

    private static let megabyte: UInt64 = 1_048_576

    func testCriterio28_memoriaConstanteEmExportacaoLonga() async throws {
        guard ProcessInfo.processInfo.environment["CORTADOR_STRESS"] == "1" else {
            throw XCTSkip("Defina CORTADOR_STRESS=1 para rodar o teste de estresse de memória.")
        }
        let harness = try QueueHarness()
        defer { harness.tearDown() }
        let dir = try harness.temp.subdirectory("fixtures")

        var spec = VideoFixtureSpec()
        spec.width = 1280
        spec.height = 720
        spec.frameCount = 30 * 60 * 30 // 30 min
        spec.content = .markers(counter: false)
        spec.keyFrameInterval = 60
        spec.bitRate = 1_500_000
        let source = try await FixtureGenerator.makeVideo(spec, in: dir, name: "longo")

        guard let baseline = ResidentMemory.current() else {
            throw XCTSkip("task_info indisponível neste ambiente")
        }

        // Amostragem a cada 100 ms: memória residente e índices dos clipes
        // em processamento naquele instante.
        let sampler = MemorySampler()
        let queue = harness.queue
        let sampling = Task {
            while !Task.isCancelled {
                let clips = await queue.snapshot().clips
                let processing = Set(clips.filter { $0.state == .processando }.map(\.id))
                if let rss = ResidentMemory.current() { sampler.record(rss: rss, processing: processing) }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        let clips = try await RealExport.run(source: source, clipSeconds: 180, mode: .fundoDesfocado, harness: harness)
        sampling.cancel()
        _ = await sampling.value

        XCTAssertEqual(clips.count, 10, "Todos os 10 clipes prontos")
        let peak = sampler.peak(where: { _ in true })
        // Janelas só com amostras em que há clipe em processamento e todos
        // eles estão entre os índices 0–2 (início) ou 7–9 (fim): exclui o
        // aquecimento (nada processando ainda) e o pós-fim (nada processando).
        let earlyWindow = sampler.samples(processingWithin: 0...2)
        let lateWindow = sampler.samples(processingWithin: 7...9)
        XCTAssertGreaterThan(sampler.count, 10, "Amostras suficientes")
        XCTAssertFalse(earlyWindow.isEmpty, "Sem amostras com clipes 0–2 em processamento")
        XCTAssertFalse(lateWindow.isEmpty, "Sem amostras com clipes 7–9 em processamento")
        let early = earlyWindow.max() ?? 0
        let late = lateWindow.max() ?? 0
        XCTAssertLessThanOrEqual(peak, baseline + 1024 * Self.megabyte,
                                 "Pico \(peak / Self.megabyte) MB > base \(baseline / Self.megabyte) MB + 1 GB")
        XCTAssertLessThanOrEqual(late, early + 100 * Self.megabyte,
                                 "Memória cresceu: início \(early / Self.megabyte) MB, fim \(late / Self.megabyte) MB")
    }
}

/// Amostras (memória residente, clipes em processamento) protegidas por lock.
final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(rss: UInt64, processing: Set<Int>)] = []

    func record(rss: UInt64, processing: Set<Int>) {
        lock.lock(); entries.append((rss, processing)); lock.unlock()
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

    /// Maior memória residente entre as amostras cujo conjunto em processamento satisfaz `filter`.
    func peak(where filter: (Set<Int>) -> Bool) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        return entries.filter { filter($0.processing) }.map { $0.rss }.max() ?? 0
    }

    /// Memória das amostras com ao menos um clipe em processamento e todos
    /// os clipes em processamento dentro de `range`.
    func samples(processingWithin range: ClosedRange<Int>) -> [UInt64] {
        lock.lock(); defer { lock.unlock() }
        return entries.filter { !$0.processing.isEmpty && $0.processing.allSatisfy(range.contains) }
            .map { $0.rss }
    }
}
