import XCTest
import AVFoundation
import CoreMedia
@testable import CortadorReelsCore

/// Critérios 4 a 9: fixture de marcadores 16:9 com GOP longo (quadro-chave a
/// cada 10 s), modo corte central. Pontos de corte verificados pelo contador
/// do primeiro e do último quadro de cada clipe.
final class SegmentationTests: XCTestCase {
    private var harness: QueueHarness!

    override func setUpWithError() throws {
        harness = try QueueHarness()
    }

    override func tearDown() {
        harness.tearDown()
        harness = nil
    }

    /// Centros das células do contador no clipe (corte central de 1920 × 1080).
    private var counterCenters: [CGPoint] {
        let mapping = ExpectedPositions.mapping(sourceWidth: 1920, sourceHeight: 1080, mode: .corteCentral)
        return MarkerLayout(width: 1920, height: 1080).cellCenters().map(mapping.point)
    }

    private func assertSegmentation(seconds: Double, clipSeconds: Int, expectedFrames: [Int],
                                    file: StaticString = #filePath, line: UInt = #line) async throws {
        let dir = try harness.temp.subdirectory("fixtures")
        let source = try await FixtureGenerator.markersLongGOP(seconds: seconds, in: dir, name: "marcadores")
        let clips = try await RealExport.run(source: source, clipSeconds: clipSeconds, mode: .corteCentral, harness: harness)
        XCTAssertEqual(clips.count, expectedFrames.count, "Quantidade de clipes", file: file, line: line)

        var expectedStart = 0
        var previousLast: Int?
        for (i, clip) in clips.enumerated() where i < expectedFrames.count {
            let readout = try await FrameProbe.readVideo(clip)
            XCTAssertEqual(readout.frameCount, expectedFrames[i], "Quadros do clipe \(i + 1)", file: file, line: line)
            guard let first = readout.first, let last = readout.last else {
                XCTFail("Clipe \(i + 1) sem quadros", file: file, line: line); continue
            }
            let firstCounter = FrameProbe.readCounter(first, cellCenters: counterCenters)
            let lastCounter = FrameProbe.readCounter(last, cellCenters: counterCenters)
            XCTAssertEqual(firstCounter, expectedStart, "Primeiro quadro do clipe \(i + 1)", file: file, line: line)
            XCTAssertEqual(lastCounter, expectedStart + expectedFrames[i] - 1, "Último quadro do clipe \(i + 1)", file: file, line: line)
            if let previousLast {
                XCTAssertEqual(firstCounter, previousLast + 1, "Clipes não contíguos", file: file, line: line)
            }
            previousLast = lastCounter
            expectedStart += expectedFrames[i]
        }
    }

    func testCriterio4_cincoMinutos() async throws {
        try await assertSegmentation(seconds: 300, clipSeconds: 60, expectedFrames: Array(repeating: 1800, count: 5))
    }

    func testCriterio5_doisMinutosEDez() async throws {
        try await assertSegmentation(seconds: 130, clipSeconds: 60, expectedFrames: [1800, 1800, 300])
    }

    func testCriterio6_doisMinutosEDois() async throws {
        try await assertSegmentation(seconds: 122, clipSeconds: 60, expectedFrames: [1800, 1800])
    }

    func testCriterio7_quarentaSegundos() async throws {
        try await assertSegmentation(seconds: 40, clipSeconds: 60, expectedFrames: [1200])
    }

    func testCriterio8_seisMinutosEm180s() async throws {
        try await assertSegmentation(seconds: 360, clipSeconds: 180, expectedFrames: [5400, 5400])
    }

    // MARK: Critério 9 — início deslocado

    func testCriterio9_inicioDeslocadoComecaNoContadorZero() async throws {
        let dir = try harness.temp.subdirectory("fixtures")
        let source = try await makeShiftedFixture(in: dir)

        let clip = try await RealExport.single(source: source, clipSeconds: 60, mode: .corteCentral, harness: harness)
        let readout = try await FrameProbe.readVideo(clip)
        guard let first = readout.first, let second = readout.second else { return XCTFail("Clipe sem quadros") }
        XCTAssertEqual(FrameProbe.readCounter(first, cellCenters: counterCenters), 0, "Primeiro quadro exibível")
        XCTAssertEqual(FrameProbe.readCounter(second, cellCenters: counterCenters), 1, "Sem quadros repetidos")
        // Sem quadro preto no início: o fundo cinza está presente.
        XCTAssertGreaterThan(first.meanLuma(CGRect(x: 0, y: 0, width: 1080, height: 200)), 40)
        XCTAssertEqual(readout.frameCount, 150)
    }

    /// Fixture com a 1ª amostra 0,5 s depois do startSession(.zero). Verifica a
    /// PRÉ-CONDIÇÃO timeRange.start = 0,5 s (±1 quadro); se o AVFoundation não a
    /// produzir, monta o fixture com AVMutableComposition (edit vazio). O
    /// critério nunca é avaliado sobre uma pré-condição falsa.
    private func makeShiftedFixture(in dir: URL) async throws -> URL {
        var spec = VideoFixtureSpec()
        spec.frameCount = 150
        spec.firstSampleOffset = CMTime(value: 1, timescale: 2)
        let direct = try await FixtureGenerator.makeVideo(spec, in: dir, name: "deslocado")
        if try await startMatches(direct) { return direct }

        var plain = VideoFixtureSpec()
        plain.frameCount = 150
        let base = try await FixtureGenerator.makeVideo(plain, in: dir, name: "base")
        let composed = try await insertEmptyEdit(base, in: dir)
        guard try await startMatches(composed) else {
            throw FixtureError.preconditionFailed("timeRange.start ≠ 0,5 s nos dois métodos")
        }
        return composed
    }

    private func startMatches(_ url: URL) async throws -> Bool {
        let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first
        guard let range = try await track?.load(.timeRange) else { return false }
        return abs(CMTimeGetSeconds(range.start) - 0.5) <= 1.0 / 30
    }

    private func insertEmptyEdit(_ source: URL, in dir: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let src = try await asset.loadTracks(withMediaType: .video).first else { throw ProbeError.noTrack }
        let range = try await src.load(.timeRange)
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw FixtureError.writerFailed("composição")
        }
        try track.insertTimeRange(range, of: src, at: CMTime(value: 1, timescale: 2))

        let out = dir.appendingPathComponent("deslocado-composicao.mov")
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw FixtureError.writerFailed("export session")
        }
        session.outputURL = out
        session.outputFileType = .mov
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { c.resume() }
        }
        guard session.status == .completed else {
            throw session.error ?? FixtureError.writerFailed("export passthrough")
        }
        return out
    }
}
