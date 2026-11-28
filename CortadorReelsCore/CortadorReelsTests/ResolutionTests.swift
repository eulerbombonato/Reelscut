import XCTest
import AVFoundation
import CoreMedia
@testable import CortadorReelsCore

/// Critério 27 (fatia 1.1, 6.7): resoluções, PAR, 120 fps e HEVC 10 bits.
/// Fixtures sintéticos em $TMPDIR; nenhum vídeo real.
final class ResolutionTests: XCTestCase {
    private var harnesses: [QueueHarness] = []
    private let tolerance = 4.0

    override func tearDown() {
        harnesses.forEach { $0.tearDown() }
        harnesses = []
    }

    private func makeHarness() throws -> QueueHarness {
        let h = try QueueHarness()
        harnesses.append(h)
        return h
    }

    /// Escala da tabela de 6.3 sobre a dimensão de EXIBIÇÃO, calculada pelo
    /// teste (independente do Reframer). "Já vertical" (±2% de 9:16) sempre
    /// usa corte central.
    private func expectedMapping(displayWidth w: Double, displayHeight h: Double,
                                 mode: ReframeMode) -> ExpectedPositions.Mapping {
        let alreadyVertical = abs((w / h) / (1080.0 / 1920.0) - 1) <= 0.02
        let probeMode: ExpectedPositions.Mode = (alreadyVertical || mode == .corteCentral) ? .corteCentral : .fundoDesfocado
        return ExpectedPositions.mapping(sourceWidth: w, sourceHeight: h, mode: probeMode)
    }

    /// Exporta `source` no modo dado e verifica perfil, quadros e marcador central.
    private func assertVariation(_ source: URL, displayWidth w: Int, displayHeight h: Int,
                                 frames: Int, mode: ReframeMode, _ label: String,
                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        let harness = try makeHarness()
        let clip = try await RealExport.single(source: source, mode: mode, harness: harness)
        try await ReelsProfileAssertions.assertProfile(clip, file: file, line: line)

        let readout = try await FrameProbe.readVideo(clip)
        XCTAssertEqual(readout.frameCount, frames, "\(label): quadros", file: file, line: line)
        guard let first = readout.first else { return XCTFail("\(label): sem quadros", file: file, line: line) }

        let mapping = expectedMapping(displayWidth: Double(w), displayHeight: Double(h), mode: mode)
        let expected = mapping.rect(MarkerLayout(width: Double(w), height: Double(h)).rect(.center))
        XCTAssertEqual(Double(expected.midX), 540, accuracy: 0.5, "\(label): conta do teste", file: file, line: line)
        XCTAssertEqual(Double(expected.midY), 960, accuracy: 0.5, "\(label): conta do teste", file: file, line: line)

        guard let m = FrameProbe.measureMarker(first, expectedCenter: CGPoint(x: 540, y: 960)) else {
            return XCTFail("\(label): marcador central ausente", file: file, line: line)
        }
        XCTAssertEqual(Double(m.midX), 540, accuracy: tolerance, "\(label): centro x", file: file, line: line)
        XCTAssertEqual(Double(m.midY), 960, accuracy: tolerance, "\(label): centro y", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(m.width - m.height), 2, "\(label): não é quadrado \(m.size)", file: file, line: line)
        XCTAssertEqual(Double(m.width), 64 * mapping.scale, accuracy: tolerance, "\(label): lado", file: file, line: line)
    }

    // MARK: Resoluções e PAR

    func testCriterio27_resolucoesVariadasNosDoisModos() async throws {
        struct Case { let name: String; let w: Int; let h: Int; let par: (h: Int, v: Int)? }
        let cases = [
            Case(name: "4k", w: 3840, h: 2160, par: nil),
            Case(name: "retrato", w: 1080, h: 1920, par: nil),
            Case(name: "quadrado", w: 1080, h: 1080, par: nil),
            Case(name: "impar", w: 1281, h: 721, par: nil),
            Case(name: "par43", w: 1920, h: 1080, par: (4, 3))
        ]
        let fixtures = try makeHarness()
        let dir = try fixtures.temp.subdirectory("resolucoes")

        for c in cases {
            var spec = VideoFixtureSpec()
            spec.width = c.w
            spec.height = c.h
            spec.frameCount = 90
            spec.content = .markers(counter: false)
            spec.pixelAspect = c.par
            let source = try await FixtureGenerator.makeVideo(spec, in: dir, name: c.name)

            // Pré-condição do fixture: dimensão de exibição (e PAR) como
            // especificado. Se falhar, o problema é do FIXTURE (ex.: o encoder
            // H.264 arredondou 1281 × 721 para dimensões pares), não do
            // exportador: o caso é encerrado sem seguir para as asserções de
            // clipe, que falhariam com mensagens enganosas.
            let input = try await AssetInspector().validate(url: source)
            let display = input.facts.displaySize
            guard abs(Double(display.width) - Double(c.w)) <= 0.5,
                  abs(Double(display.height) - Double(c.h)) <= 0.5 else {
                XCTFail("\(c.name): FIXTURE inválido — exibição \(Int(display.width)) × \(Int(display.height)), "
                        + "esperado \(c.w) × \(c.h) (codificado \(Int(input.facts.encodedSize.width)) × "
                        + "\(Int(input.facts.encodedSize.height))). Caso ignorado; asserções de clipe não executadas.")
                continue
            }
            if let par = c.par {
                let expectedPAR = PixelAspect(horizontalSpacing: par.h, verticalSpacing: par.v)
                guard input.facts.pixelAspect == expectedPAR,
                      abs(Double(input.facts.encodedSize.width) - 1440) <= 0.5 else {
                    XCTFail("\(c.name): FIXTURE inválido — PAR \(input.facts.pixelAspect), codificado "
                            + "\(Int(input.facts.encodedSize.width)); esperado \(par.h):\(par.v) sobre 1440 "
                            + "(o fixture precisa gravar o pasp). Caso ignorado; asserções de clipe não executadas.")
                    continue
                }
            }

            for mode in ReframeMode.allCases {
                try await assertVariation(source, displayWidth: c.w, displayHeight: c.h, frames: 90,
                                          mode: mode, "\(c.name)/\(mode.rawValue)")
            }
        }
    }

    // MARK: 120 fps

    func testCriterio27_120fpsSaiEm30fps() async throws {
        let harness = try makeHarness()
        let dir = try harness.temp.subdirectory("fixtures")
        var spec = VideoFixtureSpec()
        spec.timing = .constant(fps: 120)
        spec.frameCount = 600 // 5 s
        let source = try await FixtureGenerator.makeVideo(spec, in: dir, name: "f120")

        let clip = try await RealExport.single(source: source, mode: .corteCentral, harness: harness)
        try await ReelsProfileAssertions.assertProfile(clip)
        let readout = try await FrameProbe.readVideo(clip)
        XCTAssertEqual(readout.frameCount, 150)

        let mapping = ExpectedPositions.mapping(sourceWidth: 1920, sourceHeight: 1080, mode: .corteCentral)
        let centers = MarkerLayout(width: 1920, height: 1080).cellCenters().map(mapping.point)
        let times = spec.frameTimes()
        // Sanidade da conta do teste: 0, 4 e 596 no centro das faixas aceitas.
        XCTAssertEqual(OutputProfileTests.expectedSourceIndex(frameTimes: times, outputFrame: 1), 4)
        XCTAssertEqual(OutputProfileTests.expectedSourceIndex(frameTimes: times, outputFrame: 149), 596)
        guard let first = readout.first, let second = readout.second, let last = readout.last else {
            return XCTFail("Clipe sem quadros")
        }
        OutputProfileTests.assertCounter(FrameProbe.readCounter(first, cellCenters: centers),
                                         frameTimes: times, outputFrame: 0, "120 fps: primeiro")
        OutputProfileTests.assertCounter(FrameProbe.readCounter(second, cellCenters: centers),
                                         frameTimes: times, outputFrame: 1, "120 fps: segundo")
        OutputProfileTests.assertCounter(FrameProbe.readCounter(last, cellCenters: centers),
                                         frameTimes: times, outputFrame: 149, "120 fps: último")
    }

    // MARK: HEVC 10 bits

    func testCriterio27_hevc10Bits() async throws {
        let harness = try makeHarness()
        let dir = try harness.temp.subdirectory("fixtures")
        let source: URL
        do {
            source = try await HDRFixtures.makeSDR10Bit(in: dir, name: "hevc10")
        } catch let unavailable as HDRFixtures.HEVC10Unavailable {
            throw XCTSkip("\(unavailable)")
        }

        // Pré-condição: HEVC Main10 (general_profile_idc 2 no hvcC).
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let desc = try await track.load(.formatDescriptions).first else {
            return XCTFail("Fixture HEVC sem faixa de vídeo")
        }
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(desc), kCMVideoCodecType_HEVC)
        let atoms = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        if let hvcC = atoms?["hvcC"] as? Data, hvcC.count > 1 {
            XCTAssertEqual(Int(hvcC[hvcC.startIndex + 1] & 0x1F), 2, "Pré-condição: perfil Main10")
        } else {
            XCTFail("Pré-condição: fixture sem hvcC")
        }

        let clip = try await RealExport.single(source: source, mode: .fundoDesfocado, harness: harness)
        try await ReelsProfileAssertions.assertProfile(clip)
        let readout = try await FrameProbe.readVideo(clip)
        XCTAssertEqual(readout.frameCount, 90)
        guard let first = readout.first else { return XCTFail("Clipe sem quadros") }
        let luma = first.meanLuma(CGRect(x: 540 - 32, y: 960 - 32, width: 64, height: 64))
        XCTAssertEqual(luma, 128, accuracy: 6, "Luma do cinza 10 bits convertido para 8 bits")
    }
}
