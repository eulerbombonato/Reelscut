import XCTest
import AVFoundation
import CoreMedia
@testable import CortadorReelsCore

/// Critérios 17, 18 (áudio) e 19, 19b (cor HDR → SDR).
/// 19/19b também caracterizam a ToneMappingPolicy: se falharem com
/// `.padraoDaComposicao`, troque ToneMappingPolicy.current para `.explicito`.
final class AudioColorTests: XCTestCase {
    private var harness: QueueHarness!
    private let frameTolerance = 1.0 / 30

    override func setUpWithError() throws {
        harness = try QueueHarness()
    }

    override func tearDown() {
        harness.tearDown()
        harness = nil
    }

    private func export(audio: AudioFixtureSpec?, name: String, videoSeconds: Double = 5) async throws -> URL {
        let dir = try harness.temp.subdirectory("fixtures-\(name)")
        let source = try await FixtureGenerator.videoWithAudio(audio, videoSeconds: videoSeconds, in: dir, name: name)
        return try await RealExport.single(source: source, mode: .corteCentral, harness: harness)
    }

    private func durations(_ url: URL) async throws -> (video: Double, audio: Double) {
        let asset = AVURLAsset(url: url)
        guard let v = try await asset.loadTracks(withMediaType: .video).first,
              let a = try await asset.loadTracks(withMediaType: .audio).first else { throw ProbeError.noTrack }
        let vr = try await v.load(.timeRange)
        let ar = try await a.load(.timeRange)
        return (CMTimeGetSeconds(vr.duration), CMTimeGetSeconds(ar.duration))
    }

    private func slice(_ samples: [Float], from start: Double, to end: Double, rate: Double = 48_000) -> ArraySlice<Float> {
        let a = max(0, min(samples.count, Int(start * rate)))
        let b = max(a, min(samples.count, Int(end * rate)))
        return samples[a..<b]
    }

    // MARK: Critério 17

    func testCriterio17_semAudioGeraSilencioEstereo() async throws {
        let clip = try await export(audio: nil, name: "semaudio")
        let d = try await durations(clip)
        XCTAssertEqual(d.audio, d.video, accuracy: frameTolerance)
        let audio = try await FrameProbe.readAudio(clip)
        XCTAssertFalse(audio.left.isEmpty)
        XCTAssertLessThan(AudioReadout.dBFS(audio.peak(audio.left[...])), -90)
        XCTAssertLessThan(AudioReadout.dBFS(audio.peak(audio.right[...])), -90)
        try await ReelsProfileAssertions.assertProfile(clip)
    }

    // MARK: Critério 18

    func testCriterio18_downmix51ComCentralEmLeR() async throws {
        let clip = try await export(audio: AudioFixtureSpec(layout: .surround51CenterOnly, duration: 5), name: "surround")
        let audio = try await FrameProbe.readAudio(clip)
        XCTAssertGreaterThan(AudioReadout.dBFS(audio.peak(slice(audio.left, from: 1, to: 4))), -30, "Tom ausente em L")
        XCTAssertGreaterThan(AudioReadout.dBFS(audio.peak(slice(audio.right, from: 1, to: 4))), -30, "Tom ausente em R")
    }

    func testCriterio18_monoComNivelIgualEmLeR() async throws {
        let clip = try await export(audio: AudioFixtureSpec(layout: .mono, duration: 5), name: "mono")
        let audio = try await FrameProbe.readAudio(clip)
        let l = audio.rms(slice(audio.left, from: 1, to: 4))
        let r = audio.rms(slice(audio.right, from: 1, to: 4))
        XCTAssertGreaterThan(l, 0)
        XCTAssertEqual(20 * log10(l / r), 0, accuracy: 0.5, "L e R diferem mais de 0,5 dB")
    }

    func testCriterio18_audioMaisCurtoCompletadoComSilencio() async throws {
        let clip = try await export(audio: AudioFixtureSpec(layout: .stereo, duration: 3), name: "curto")
        let d = try await durations(clip)
        XCTAssertEqual(d.audio, d.video, accuracy: frameTolerance)
        let audio = try await FrameProbe.readAudio(clip)
        XCTAssertGreaterThan(AudioReadout.dBFS(audio.peak(slice(audio.left, from: 1, to: 2.5))), -30)
        XCTAssertLessThan(AudioReadout.dBFS(audio.peak(slice(audio.left, from: 3.3, to: d.video - 0.05))), -60,
                          "Trecho final deveria ser silêncio")
    }

    func testCriterio18_audioMaisLongoCortado() async throws {
        let clip = try await export(audio: AudioFixtureSpec(layout: .stereo, duration: 8), name: "longo")
        let d = try await durations(clip)
        XCTAssertEqual(d.video, 5, accuracy: frameTolerance)
        XCTAssertEqual(d.audio, d.video, accuracy: frameTolerance)
    }

    // MARK: Critério 19 — escada HLG

    func testCriterio19_escadaHLGComprimeRealces() async throws {
        let dir = try harness.temp.subdirectory("hdr")
        let source = try await HDRFixtures.makeLadder(in: dir, name: "escada")
        let clip = try await RealExport.single(source: source, mode: .corteCentral, harness: harness)
        try await ReelsProfileAssertions.assertProfile(clip)

        let readout = try await FrameProbe.readVideo(clip)
        guard let f = readout.first else { return XCTFail("Sem quadros") }
        let mapping = ExpectedPositions.mapping(sourceWidth: 1920, sourceHeight: 1080, mode: .corteCentral)
        var lumas: [Double] = []
        for i in 0..<4 {
            let r = HDRFixtures.patchRect(i)
            let center = mapping.point(CGPoint(x: r.midX, y: r.midY))
            let area = DecodedFrame.centeredSquare(center, side: 32)
            let y = f.meanLuma(area)
            let (cb, cr) = f.meanChroma(area)
            lumas.append(y)
            XCTAssertLessThanOrEqual(y, 230, "Patch \(i) saturado")
            XCTAssertEqual(cb, 128, accuracy: 4, "Patch \(i) Cb")
            XCTAssertEqual(cr, 128, accuracy: 4, "Patch \(i) Cr")
        }
        for (a, b) in zip(lumas, lumas.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b - a, 8, "Realces recortados, não comprimidos: \(lumas) — considere ToneMappingPolicy.explicito")
        }
    }

    // MARK: Critério 19b — gamut

    func testCriterio19b_verde709EmBT2020VoltaAVerdePuro() async throws {
        let dir = try harness.temp.subdirectory("gamut")
        let source = try await HDRFixtures.makeGamutPatch(in: dir, name: "gamut")
        let clip = try await RealExport.single(source: source, mode: .corteCentral, harness: harness)
        try await ReelsProfileAssertions.assertProfile(clip)

        let readout = try await FrameProbe.readVideo(clip)
        guard let f = readout.first else { return XCTFail("Sem quadros") }
        let area = DecodedFrame.centeredSquare(CGPoint(x: 540, y: 960), side: 32)
        let yy = (f.meanLuma(area) - 16) / 219
        let (cbRaw, crRaw) = f.meanChroma(area)
        let cb = (cbRaw - 128) / 224
        let cr = (crRaw - 128) / 224
        // Decodificação com a matriz BT.709 para R'G'B' normalizado.
        let r = yy + 1.5748 * cr
        let g = yy - 0.1873 * cb - 0.4681 * cr
        let b = yy + 1.8556 * cb
        XCTAssertLessThanOrEqual(r, 0.05, "R' = \(r)")
        XCTAssertLessThanOrEqual(b, 0.05, "B' = \(b)")
        XCTAssertGreaterThanOrEqual(g, 0.3, "G' = \(g)")
    }
}
