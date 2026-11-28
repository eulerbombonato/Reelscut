import XCTest
@testable import CortadorReelsCore

/// Requisito não funcional da seção 9 (fora dos critérios funcionais).
/// Só roda com CORTADOR_PERF=1:
///     CORTADOR_PERF=1 swift test --filter PerformanceTests
/// Dica: rode em release para medir de verdade:
///     CORTADOR_PERF=1 swift test -c release --filter PerformanceTests
final class PerformanceTests: XCTestCase {

    func testDezMinutos1080pPara4KEmAteCincoMinutos() async throws {
        guard ProcessInfo.processInfo.environment["CORTADOR_PERF"] == "1" else {
            throw XCTSkip("Defina CORTADOR_PERF=1 para rodar o teste de desempenho.")
        }
        let harness = try QueueHarness()
        defer { harness.tearDown() }
        let dir = try harness.temp.subdirectory("fixtures")

        var spec = VideoFixtureSpec()
        spec.frameCount = 10 * 60 * 30
        spec.keyFrameInterval = 30
        spec.bitRate = 8_000_000
        let source = try await FixtureGenerator.makeVideo(spec, in: dir, name: "referencia")

        let start = Date()
        let clips = try await RealExport.run(source: source, clipSeconds: 60, mode: .fundoDesfocado, harness: harness)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(clips.count, 10)
        XCTAssertLessThanOrEqual(elapsed, 300, "Exportação levou \(Int(elapsed)) s (limite: 300 s)")
    }
}
