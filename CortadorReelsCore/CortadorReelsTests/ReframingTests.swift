import XCTest
import AVFoundation
import CoreImage
import CoreMedia
@testable import CortadorReelsCore

/// Critérios 11, 12, 13 e 14 (com o teste de caracterização da OrientationPolicy).
/// Todas as posições vêm de ExpectedPositions (função do teste, independente do Reframer).
final class ReframingTests: XCTestCase {
    private var harness: QueueHarness!
    private let tolerance = 4.0

    override func setUpWithError() throws {
        harness = try QueueHarness()
    }

    override func tearDown() {
        harness.tearDown()
        harness = nil
    }

    private func firstFrame(width: Int, height: Int, mode: ReframeMode,
                            webcamCutout: WebcamCutout = .default,
                            rotation: FixtureRotation = .none) async throws -> DecodedFrame {
        let dir = try harness.temp.subdirectory("fixtures-\(width)x\(height)-\(rotation)-\(mode.rawValue)")
        let source = try await FixtureGenerator.markers(width: width, height: height, frames: 90,
                                                        in: dir, name: "m\(width)x\(height)\(rotation)\(mode.rawValue)",
                                                        rotation: rotation)
        let clip = try await RealExport.single(source: source, mode: mode,
                                               webcamCutout: webcamCutout, harness: harness)
        let readout = try await FrameProbe.readVideo(clip)
        guard let first = readout.first else { throw ProbeError.readerFailed }
        return first
    }

    // MARK: Auxiliares de asserção

    private func assertBorderStrips(_ f: DecodedFrame, _ label: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let width = CGFloat(FrameProbe.outputWidth)
        let height = CGFloat(FrameProbe.outputHeight)
        let edge = 16.0
        let strips = [CGRect(x: 0, y: 0, width: width, height: edge),
                      CGRect(x: 0, y: height - edge, width: width, height: edge),
                      CGRect(x: 0, y: 0, width: edge, height: height),
                      CGRect(x: width - edge, y: 0, width: edge, height: height)]
        for strip in strips {
            XCTAssertGreaterThan(f.meanLuma(strip), 40, "\(label): faixa \(strip) escura (barra?)", file: file, line: line)
        }
    }

    private func assertMarker(_ f: DecodedFrame, expected: CGRect, _ label: String,
                              file: StaticString = #filePath, line: UInt = #line) -> CGRect? {
        guard let m = FrameProbe.measureMarker(f, expectedCenter: CGPoint(x: expected.midX, y: expected.midY)) else {
            XCTFail("\(label): marcador ausente em \(expected)", file: file, line: line)
            return nil
        }
        XCTAssertEqual(Double(m.minX), Double(expected.minX), accuracy: tolerance, "\(label) minX", file: file, line: line)
        XCTAssertEqual(Double(m.maxX), Double(expected.maxX), accuracy: tolerance, "\(label) maxX", file: file, line: line)
        XCTAssertEqual(Double(m.minY), Double(expected.minY), accuracy: tolerance, "\(label) minY", file: file, line: line)
        XCTAssertEqual(Double(m.maxY), Double(expected.maxY), accuracy: tolerance, "\(label) maxY", file: file, line: line)
        return m
    }

    private func assertSquare(_ r: CGRect?, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let r else { return }
        XCTAssertLessThanOrEqual(abs(r.width - r.height), 2, "\(label) não é quadrado: \(r.size)", file: file, line: line)
    }

    // MARK: Critério 11 — corte central

    func testCriterio11_corteCentral() async throws {
        for (w, h) in [(1920, 1080), (1440, 1080), (1080, 1080)] {
            let f = try await firstFrame(width: w, height: h, mode: .corteCentral)
            let label = "\(w)x\(h)"
            assertBorderStrips(f, label)
            let side = 64.0 * FrameProbe.outputHeight / 1080.0
            let expected = CGRect(x: FrameProbe.outputWidth / 2 - side / 2,
                                  y: FrameProbe.outputHeight / 2 - side / 2,
                                  width: side, height: side)
            let m = assertMarker(f, expected: expected, "\(label) central")
            assertSquare(m, "\(label) central")
        }
    }

    func testCorteEsquerdaMantemMarcadorDaLateralEsquerda() async throws {
        let frame = try await firstFrame(width: 1920, height: 1080, mode: .corteEsquerda)
        let scaleX = FrameProbe.outputWidth / 608.0
        let scaleY = FrameProbe.outputHeight / 1080.0
        let expectedLeft = CGRect(x: 0, y: (540 - 32) * scaleY,
                                  width: 64 * scaleX, height: 64 * scaleY)
        _ = assertMarker(frame, expected: expectedLeft, "corte à esquerda")
        XCTAssertNil(FrameProbe.measureMarker(frame, expectedCenter: CGPoint(x: FrameProbe.outputWidth / 2,
                                                                               y: FrameProbe.outputHeight / 2)),
                     "O marcador central da origem não deveria aparecer no corte à esquerda")
    }

    func testWebcamCircularDaEsquerdaApareceSobreOCorteCentral() async throws {
        let cutout = WebcamCutout(centerX: 0.1, centerY: 0.5,
                                  sourceDiameterFraction: 0.36, outputDiameterFraction: 0.5)
        let frame = try await firstFrame(width: 1920, height: 1080,
                                         mode: .webcamCentralizada, webcamCutout: cutout)
        let diameter = FrameProbe.outputWidth * 0.5
        let scale = diameter / (1080 * 0.36)
        let expected = CGRect(x: (FrameProbe.outputWidth - diameter) / 2,
                              y: FrameProbe.outputHeight / 2 - 32 * scale,
                              width: 64 * scale, height: 64 * scale)
        _ = assertMarker(frame, expected: expected, "webcam sobreposta")

        let mainScaleX = FrameProbe.outputWidth / 608.0
        let mainScaleY = FrameProbe.outputHeight / 1080.0
        let topMarker = CGRect(x: FrameProbe.outputWidth / 2 - 32 * mainScaleX, y: 0,
                               width: 64 * mainScaleX, height: 64 * mainScaleY)
        _ = assertMarker(frame, expected: topMarker, "vídeo principal central preservado")
    }

    func testWebcamQuadradaDaEsquerdaApareceSobreOCorteCentral() async throws {
        let cutout = WebcamCutout(centerX: 0.1, centerY: 0.5,
                                  sourceDiameterFraction: 0.36, outputDiameterFraction: 0.5,
                                  shape: .square)
        let frame = try await firstFrame(width: 1920, height: 1080,
                                         mode: .webcamCentralizada, webcamCutout: cutout)
        let diameter = FrameProbe.outputWidth * 0.5
        let scale = diameter / (1080 * 0.36)
        let expected = CGRect(x: (FrameProbe.outputWidth - diameter) / 2,
                              y: FrameProbe.outputHeight / 2 - 32 * scale,
                              width: 64 * scale, height: 64 * scale)
        _ = assertMarker(frame, expected: expected, "webcam quadrada sobreposta")
    }

    func testWebcamPodeSerReposicionadaERenderizadaComBorda() async throws {
        let cutout = WebcamCutout(centerX: 0.1, centerY: 0.5,
                                  sourceDiameterFraction: 0.36, outputDiameterFraction: 0.5,
                                  outputCenterX: 0.25, outputCenterY: 0.7,
                                  borderEnabled: true)
        let frame = try await firstFrame(width: 1920, height: 1080,
                                         mode: .webcamCentralizada, webcamCutout: cutout)
        let diameter = FrameProbe.outputWidth * 0.5
        let border = 16.0
        let scale = (diameter - 2 * border) / (1080 * 0.36)
        let expected = CGRect(x: FrameProbe.outputWidth * 0.25 - diameter / 2,
                              y: FrameProbe.outputHeight * 0.7 - diameter / 2 + border
                                + (540 - 345.6 - 32) * scale,
                              width: 64 * scale + border, height: 64 * scale)
        _ = assertMarker(frame, expected: expected, "webcam reposicionada com borda")
    }

    // MARK: Critério 12 — fundo desfocado

    func testCriterio12_fundoDesfocado() async throws {
        for (w, h) in [(1920, 1080), (1440, 1080), (1080, 1080)] {
            let f = try await firstFrame(width: w, height: h, mode: .fundoDesfocado)
            let label = "\(w)x\(h)"
            let layout = MarkerLayout(width: Double(w), height: Double(h))
            let mapping = ExpectedPositions.mapping(sourceWidth: Double(w), sourceHeight: Double(h), mode: .fundoDesfocado)

            for marker in [MarkerColor.top, .bottom, .left, .right] {
                _ = assertMarker(f, expected: mapping.rect(layout.rect(marker)), "\(label) \(marker)")
            }
            let center = assertMarker(f, expected: mapping.rect(layout.rect(.center)), "\(label) central")
            assertSquare(center, "\(label) central")

            let fgTop = mapping.dy
            let fgBottom = mapping.dy + Double(h) * mapping.scale
            XCTAssertGreaterThan(f.meanLuma(CGRect(x: 0, y: 0, width: FrameProbe.outputWidth, height: fgTop - 4)),
                                 40, "\(label) faixa acima")
            XCTAssertGreaterThan(f.meanLuma(CGRect(x: 0, y: fgBottom + 4, width: FrameProbe.outputWidth,
                                                    height: FrameProbe.outputHeight - fgBottom - 4)), 40,
                                 "\(label) faixa abaixo")
        }
    }

    // MARK: Critério 13 — 1080 × 2340

    func testCriterio13_entradaMaisAltaQue916() async throws {
        let layout = MarkerLayout(width: 1080, height: 2340)

        // Fundo desfocado: primeiro plano em x 97–983.
        let blur = try await firstFrame(width: 1080, height: 2340, mode: .fundoDesfocado)
        let mBlur = ExpectedPositions.mapping(sourceWidth: 1080, sourceHeight: 2340, mode: .fundoDesfocado)
        XCTAssertEqual(mBlur.dx, 194, accuracy: tolerance)
        for marker in [MarkerColor.top, .bottom, .left, .right] {
            _ = assertMarker(blur, expected: mBlur.rect(layout.rect(marker)), "blur \(marker)")
        }
        if let left = FrameProbe.measureMarker(blur, expectedCenter: mBlur.point(CGPoint(x: 32, y: 1170))),
           let right = FrameProbe.measureMarker(blur, expectedCenter: mBlur.point(CGPoint(x: 1048, y: 1170))) {
            XCTAssertEqual(Double(left.minX), 194, accuracy: tolerance, "Borda esquerda do primeiro plano")
            XCTAssertEqual(Double(right.maxX), 1966, accuracy: tolerance, "Borda direita do primeiro plano")
        }
        XCTAssertGreaterThan(blur.meanLuma(CGRect(x: 0, y: 0, width: 180, height: FrameProbe.outputHeight)),
                             40, "faixa lateral esquerda")
        XCTAssertGreaterThan(blur.meanLuma(CGRect(x: FrameProbe.outputWidth - 180, y: 0,
                                                  width: 180, height: FrameProbe.outputHeight)),
                             40, "faixa lateral direita")

        // Corte central: mantém y 210–2130 na origem.
        let crop = try await firstFrame(width: 1080, height: 2340, mode: .corteCentral)
        let cropMapping = ExpectedPositions.mapping(sourceWidth: 1080, sourceHeight: 2340, mode: .corteCentral)
        _ = assertMarker(crop, expected: cropMapping.rect(layout.rect(.left)),
                         "corte esquerdo")
        _ = assertMarker(crop, expected: cropMapping.rect(layout.rect(.right)),
                         "corte direito")
        XCTAssertNil(FrameProbe.measureMarker(crop, expectedCenter: CGPoint(x: FrameProbe.outputWidth / 2, y: 4)),
                     "Marcador superior deveria ter sido cortado")
        XCTAssertNil(FrameProbe.measureMarker(crop, expectedCenter: CGPoint(x: FrameProbe.outputWidth / 2,
                                                                             y: FrameProbe.outputHeight - 5)),
                     "Marcador inferior deveria ter sido cortado")
        assertBorderStrips(crop, "1080x2340 corte")
    }

    // MARK: Critério 14 — orientação

    /// Caracterização (escrita antes do critério): o request.sourceImage do
    /// handler já chega com o preferredTransform aplicado? O resultado indica
    /// o valor correto de OrientationPolicy.current.
    func testCaracterizacaoOrientacaoDoSourceImage() async throws {
        let dir = try harness.temp.subdirectory("caracterizacao")
        let source = try await FixtureGenerator.markers(width: 1080, height: 1920, frames: 30,
                                                        in: dir, name: "rot90", rotation: .r90)
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ProbeError.noTrack }

        let box = ExtentBox()
        let composition = try await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                box.record(request.sourceImage.extent)
                request.finish(with: request.sourceImage, context: nil)
            })
        composition.frameDuration = CMTime(value: 1, timescale: 30)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.videoComposition = composition
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        _ = output.copyNextSampleBuffer()
        reader.cancelReading()

        guard let extent = box.first else { return XCTFail("Handler não foi chamado") }
        let observed: OrientationPolicy = extent.height > extent.width ? .composicaoJaAplica : .reframerAplica
        XCTAssertEqual(OrientationPolicy.current, observed,
                       "Caracterização: sourceImage \(extent.size) — troque OrientationPolicy.current para .\(observed.rawValue)")
    }

    func testCriterio14_rotacoesSaemEmPe() async throws {
        let layout = MarkerLayout(width: 1080, height: 1920)
        let mapping = ExpectedPositions.mapping(sourceWidth: 1080, sourceHeight: 1920, mode: .corteCentral)
        for rotation in FixtureRotation.allCases {
            let f = try await firstFrame(width: 1080, height: 1920, mode: .fundoDesfocado, rotation: rotation)
            let label = "\(rotation)"
            assertBorderStrips(f, label)
            for marker in [MarkerColor.top, .bottom, .left, .right] {
                let expected = mapping.rect(layout.rect(marker))
                if let m = assertMarker(f, expected: expected, "\(label) \(marker)") {
                    XCTAssertEqual(FrameProbe.classifyMarker(f, rect: m), marker, "\(label): marcador do lado errado")
                }
            }
            let center = assertMarker(f, expected: mapping.rect(layout.rect(.center)), "\(label) central")
            assertSquare(center, "\(label) central")
        }
    }
}

final class ExtentBox: @unchecked Sendable {
    private let lock = NSLock()
    private var extents: [CGRect] = []

    func record(_ e: CGRect) { lock.lock(); extents.append(e); lock.unlock() }
    var first: CGRect? { lock.lock(); defer { lock.unlock() }; return extents.first }
}
