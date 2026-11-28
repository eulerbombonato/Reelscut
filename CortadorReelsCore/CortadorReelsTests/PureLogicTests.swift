import XCTest
import CoreGraphics
@testable import CortadorReelsCore

/// Testes rápidos, sem mídia: ExportProfile, Segmenter, geometria do Reframer
/// (tabela 6.3), OutputNaming (24), estimativa (25) e Preferences.
final class PureLogicTests: XCTestCase {

    // MARK: ExportProfile (seção 5)

    func testExportProfileCentralizaParametrosDaSecao5() {
        let p = ExportProfile.reels
        XCTAssertEqual(p.outputWidth, 2160)
        XCTAssertEqual(p.outputHeight, 3840)
        XCTAssertEqual(p.videoCodec, .h264HighAutoLevel)
        XCTAssertEqual(p.bitDepth, 8)
        XCTAssertEqual(p.colorStandard, .itur709)
        XCTAssertEqual(p.framesPerSecond, 30)
        XCTAssertEqual(p.maxKeyFrameInterval, 60)
        XCTAssertEqual(p.averageVideoBitRate, 40_000_000)
        XCTAssertEqual(p.maxAcceptedVideoBitRate, 80_000_000)
        XCTAssertEqual(p.backgroundBlurRadius, 40)
        XCTAssertEqual(p.webcamBorderWidth, 16)
        XCTAssertEqual(p.audioFormat, .aacLC)
        XCTAssertEqual(p.audioSampleRate, 48_000)
        XCTAssertEqual(p.audioChannels, 2)
        XCTAssertEqual(p.audioBitRate, 128_000)
        XCTAssertEqual(p.minClipDuration, 3)
        XCTAssertEqual(p.maxClipDuration, 180)
        XCTAssertEqual(p.defaultClipDuration, 60)
        XCTAssertEqual(p.lastVerified, "2025-01")
        XCTAssertEqual(p.fileExtension, "mp4")
        XCTAssertTrue(p.optimizeForNetworkUse)
        XCTAssertEqual(p.avProfileLevel, "H264_High_AutoLevel")
        XCTAssertEqual(p.frameDuration.value, 1)
        XCTAssertEqual(p.frameDuration.timescale, 30)
    }

    // MARK: Segmenter (critérios 4–8 em contagem de quadros)

    private let segmenter = Segmenter()

    private func frames(_ seconds: Int) -> Int { seconds * 30 }

    func testCriterio4_cincoMinutosEm60s() throws {
        let s = try segmenter.segments(totalFrames: frames(300), clipDurationSeconds: 60)
        XCTAssertEqual(s.count, 5)
        XCTAssertTrue(s.allSatisfy { $0.frameCount == 1800 })
        assertContiguous(s)
    }

    func testCriterio5_doisMinutosEDezSegundos() throws {
        let s = try segmenter.segments(totalFrames: frames(130), clipDurationSeconds: 60)
        XCTAssertEqual(s.map(\.frameCount), [1800, 1800, 300])
        assertContiguous(s)
    }

    func testCriterio6_restanteMenorQue3sDescartado() throws {
        let s = try segmenter.segments(totalFrames: frames(122), clipDurationSeconds: 60)
        XCTAssertEqual(s.map(\.frameCount), [1800, 1800])
    }

    func testCriterio7_videoMaisCurtoQueN() throws {
        let s = try segmenter.segments(totalFrames: frames(40), clipDurationSeconds: 60)
        XCTAssertEqual(s, [ClipSegment(index: 0, frameStart: 0, frameCount: 1200)])
    }

    func testCriterio8_seisMinutosEm180s() throws {
        let s = try segmenter.segments(totalFrames: frames(360), clipDurationSeconds: 180)
        XCTAssertEqual(s.map(\.frameCount), [5400, 5400])
        assertContiguous(s)
    }

    func testRestanteDeExatamente3sEhMantido() throws {
        let s = try segmenter.segments(totalFrames: frames(63), clipDurationSeconds: 60)
        XCTAssertEqual(s.map(\.frameCount), [1800, 90])
    }

    func testNForaDaFaixaEhRecusadoELimitesAceitos() throws {
        XCTAssertThrowsError(try segmenter.segments(totalFrames: 1000, clipDurationSeconds: 2))
        XCTAssertThrowsError(try segmenter.segments(totalFrames: 1000, clipDurationSeconds: 181))
        XCTAssertNoThrow(try segmenter.segments(totalFrames: 1000, clipDurationSeconds: 3))
        XCTAssertNoThrow(try segmenter.segments(totalFrames: 1000, clipDurationSeconds: 180))
    }

    func testPisoDoRestanteEmFontesFracionarias() {
        // 29,97 fps: 130,0 s de referência racional exata.
        XCTAssertEqual(segmenter.totalFrames(durationValue: 130 * 600, timescale: 600), 3900)
        // 2,9999 s → 89 quadros (piso), não 90.
        XCTAssertEqual(segmenter.totalFrames(durationValue: 29_999, timescale: 10_000), 89)
        XCTAssertEqual(segmenter.totalFrames(durationSeconds: 130.0), 3900)
    }

    private func assertContiguous(_ s: [ClipSegment], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(s.first?.frameStart, 0, file: file, line: line)
        for (a, b) in zip(s, s.dropFirst()) {
            XCTAssertEqual(b.frameStart, a.frameEnd, "Clipes não contíguos", file: file, line: line)
        }
    }

    // MARK: Transcrição, sugestões e legendas

    func testCaptionCueBuilderAgrupaFrasesEPausasComTemposDeQuadro() {
        let words = [
            TranscriptWord(text: "Olá,", startSeconds: 0.1, durationSeconds: 0.2, confidence: 0.9),
            TranscriptWord(text: "mundo.", startSeconds: 0.4, durationSeconds: 0.3, confidence: 0.9),
            TranscriptWord(text: "Próximo", startSeconds: 1.2, durationSeconds: 0.2, confidence: 0.9),
            TranscriptWord(text: "assunto", startSeconds: 1.5, durationSeconds: 0.4, confidence: 0.9)
        ]

        let cues = CaptionCueBuilder.build(words: words, framesPerSecond: 30, totalFrames: 300)

        XCTAssertEqual(cues, [
            CaptionCue(startFrame: 3, endFrame: 27, text: "Olá, mundo."),
            CaptionCue(startFrame: 36, endFrame: 63, text: "Próximo assunto")
        ])
    }

    func testHighlightSuggesterPrefereJanelasComFalaSemSobreporTrechos() throws {
        let words = stride(from: 10.0, to: 30.0, by: 0.4).map {
            TranscriptWord(text: "fala", startSeconds: $0, durationSeconds: 0.25, confidence: 0.9)
        } + stride(from: 65.0, to: 85.0, by: 0.4).map {
            TranscriptWord(text: "ideia", startSeconds: $0, durationSeconds: 0.25, confidence: 0.95)
        }

        let suggestions = try HighlightSuggester.suggest(
            words: words, totalFrames: frames(120), clipDurationSeconds: 30, numberOfClips: 2)

        XCTAssertEqual(suggestions.count, 2)
        XCTAssertTrue(suggestions.allSatisfy { segment in
            words.contains { $0.startSeconds < Double(segment.frameEnd) / 30
                && $0.endSeconds > Double(segment.frameStart) / 30 }
        })
        for (first, next) in zip(suggestions, suggestions.dropFirst()) {
            XCTAssertLessThanOrEqual(first.frameEnd, next.frameStart)
        }
    }

    func testCaptionOverlayRendererCriaImagemNoTamanhoEsperado() throws {
        let image = try CaptionOverlayRenderer.image(text: "Olá, mundo!", font: .avenirNext)
        XCTAssertEqual(image.extent.width, 900)
        XCTAssertGreaterThan(image.extent.height, 50)
    }

    func testCaptionSettingsMigraPreferenciasSemPosicaoETamanho() throws {
        let data = Data(#"{"isEnabled":true,"font":"menlo"}"#.utf8)
        let settings = try JSONDecoder().decode(CaptionSettings.self, from: data)
        XCTAssertEqual(settings.fontSize, 50)
        XCTAssertEqual(settings.centerX, 0.5)
        XCTAssertEqual(settings.centerY, 0.87)
    }

    func testCaptionWidthAdaptaAoPosicionamentoHorizontal() {
        XCTAssertEqual(CaptionSettings.maximumTextWidth(outputWidth: 1080, centerX: 0.5), 900)
        XCTAssertEqual(CaptionSettings.maximumTextWidth(outputWidth: 1080, centerX: 0.1), 176, accuracy: 0.001)
    }

    // MARK: Reframer (tabela 6.3)

    private let reframer = Reframer()

    func testTabela63_corteCentralEFundoDesfocado() {
        struct Row { let w, h: CGFloat; let kept: CGRect; let fg: CGRect }
        let table = [
            Row(w: 1920, h: 1080, kept: CGRect(x: 656, y: 0, width: 608, height: 1080),
                fg: CGRect(x: 0, y: 1312, width: 2160, height: 1216)),
            Row(w: 1440, h: 1080, kept: CGRect(x: 416, y: 0, width: 608, height: 1080),
                fg: CGRect(x: 0, y: 1110, width: 2160, height: 1620)),
            Row(w: 1080, h: 1080, kept: CGRect(x: 236, y: 0, width: 608, height: 1080),
                fg: CGRect(x: 0, y: 840, width: 2160, height: 2160)),
            Row(w: 1080, h: 2340, kept: CGRect(x: 0, y: 210, width: 1080, height: 1920),
                fg: CGRect(x: 194, y: 0, width: 1772, height: 3840))
        ]
        for row in table {
            let g = reframer.geometry(for: CGSize(width: row.w, height: row.h), requested: .fundoDesfocado)
            XCTAssertEqual(g.keptSourceRect, row.kept, "\(row.w)x\(row.h) corte central")
            XCTAssertEqual(g.foregroundRect, row.fg, "\(row.w)x\(row.h) fundo desfocado")
            XCTAssertEqual(g.layout, .fundoDesfocado)
        }
        let g169 = reframer.geometry(for: CGSize(width: 1920, height: 1080), requested: .corteCentral)
        XCTAssertEqual(g169.coverScale, 3840.0 / 1080.0, accuracy: 1e-9)
        XCTAssertEqual(g169.layout, .corteCentral)
        let gTall = reframer.geometry(for: CGSize(width: 1080, height: 2340), requested: .corteCentral)
        XCTAssertEqual(gTall.coverScale, 2.0, accuracy: 1e-9)
    }

    func testJaVerticalUsaSempreCorteCentral() {
        XCTAssertTrue(reframer.isAlreadyVertical(CGSize(width: 1080, height: 1920)))
        // 2% de tolerância: 0,5625 × 1,019 ainda é vertical; × 1,03 não é.
        XCTAssertTrue(reframer.isAlreadyVertical(CGSize(width: 1080 * 1.019, height: 1920)))
        XCTAssertFalse(reframer.isAlreadyVertical(CGSize(width: 1080 * 1.03, height: 1920)))
        let g = reframer.geometry(for: CGSize(width: 1080, height: 1920), requested: .fundoDesfocado)
        XCTAssertEqual(g.layout, .corteCentral)
    }

    func testCorteEsquerdaMantemLadoEsquerdoDaOrigem() {
        let geometry = reframer.geometry(for: CGSize(width: 1920, height: 1080),
                                        requested: .corteEsquerda)
        XCTAssertEqual(geometry.layout, .corteCentral)
        XCTAssertEqual(geometry.keptSourceRect, CGRect(x: 0, y: 0, width: 608, height: 1080))
    }

    func testWebcamCentralizadaMantemCortePrincipalECropCircular() {
        let cutout = WebcamCutout(centerX: 0.15, centerY: 0.4,
                                  sourceDiameterFraction: 0.3, outputDiameterFraction: 0.5)
        let geometry = reframer.geometry(for: CGSize(width: 1920, height: 1080),
                                         requested: .webcamCentralizada,
                                         webcamCutout: cutout)

        XCTAssertEqual(geometry.layout, .corteCentral)
        XCTAssertEqual(geometry.keptSourceRect, CGRect(x: 656, y: 0, width: 608, height: 1080))
        XCTAssertEqual(geometry.webcamSourceRect, CGRect(x: 126, y: 270, width: 324, height: 324))
        XCTAssertEqual(geometry.webcamOutputRect, CGRect(x: 540, y: 1380, width: 1080, height: 1080))
        XCTAssertEqual(geometry.webcamShape, .circular)

        let square = WebcamCutout(centerX: 0.15, centerY: 0.4,
                                  sourceDiameterFraction: 0.3, outputDiameterFraction: 0.5,
                                  shape: .square)
        XCTAssertEqual(reframer.geometry(for: CGSize(width: 1920, height: 1080),
                                         requested: .webcamCentralizada,
                                         webcamCutout: square).webcamShape, .square)

        let positioned = WebcamCutout(outputDiameterFraction: 0.5,
                                      outputCenterX: 0.25, outputCenterY: 0.7,
                                      borderEnabled: true)
        let positionedGeometry = reframer.geometry(for: CGSize(width: 1920, height: 1080),
                                                    requested: .webcamCentralizada,
                                                    webcamCutout: positioned)
        XCTAssertEqual(positionedGeometry.webcamOutputRect,
                       CGRect(x: 0, y: 2148, width: 1080, height: 1080))
        XCTAssertTrue(positionedGeometry.webcamBorderEnabled)
    }

    func testWebcamCutoutAntigoDecodificaComoCircular() throws {
        let data = Data(#"{"centerX":0.2,"centerY":0.4,"sourceDiameterFraction":0.3,"outputDiameterFraction":0.5}"#.utf8)
        let cutout = try JSONDecoder().decode(WebcamCutout.self, from: data)
        XCTAssertEqual(cutout.centerX, 0.2)
        XCTAssertEqual(cutout.shape, .circular)
    }

    func testFormatoWebcamPodeVoltarDeQuadradoParaRedondo() {
        let (defaults, suiteName) = TestDefaults.make()
        defer { TestDefaults.destroy(defaults, suiteName: suiteName) }
        let preferences = Preferences(defaults: defaults)

        var cutout = WebcamCutout.default
        cutout.shape = .square
        preferences.defaultWebcamCutout = cutout

        cutout = preferences.defaultWebcamCutout
        cutout.shape = .circular
        preferences.defaultWebcamCutout = cutout

        XCTAssertEqual(Preferences(defaults: defaults).defaultWebcamCutout.shape, .circular)
    }

    func testArredondamentoParaPar() {
        XCTAssertEqual(Reframer.roundToEven(607.5), 608)
        XCTAssertEqual(Reframer.roundToEven(886.15), 886)
        XCTAssertEqual(Reframer.roundToEven(810), 810)
    }

    func testDimensaoDeExibicaoComRotacaoEPAR() {
        let rot90 = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        XCTAssertEqual(Reframer.displaySize(encodedSize: CGSize(width: 1920, height: 1080),
                                            preferredTransform: rot90, pixelAspect: .square),
                       CGSize(width: 1080, height: 1920))
        // Anamórfico 1440 × 1080 com PAR 4:3 → 1920 × 1080.
        XCTAssertEqual(Reframer.displaySize(encodedSize: CGSize(width: 1440, height: 1080),
                                            preferredTransform: .identity,
                                            pixelAspect: PixelAspect(horizontalSpacing: 4, verticalSpacing: 3)),
                       CGSize(width: 1920, height: 1080))
        let scale = Reframer.pixelAspectScaleInDisplay(pixelAspect: PixelAspect(horizontalSpacing: 4, verticalSpacing: 3),
                                                       preferredTransform: rot90)
        XCTAssertEqual(scale.x, 1)
        XCTAssertEqual(scale.y, 4.0 / 3.0, accuracy: 1e-9)
    }

    func testOrientationPolicyConverteTransformacaoParaCoreImage() {
        let rot90 = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let ci = OrientationPolicy.coreImageTransform(from: rot90)
        XCTAssertEqual(ci.a, 0); XCTAssertEqual(ci.b, -1); XCTAssertEqual(ci.c, 1); XCTAssertEqual(ci.d, 0)
        XCTAssertNil(OrientationPolicy.composicaoJaAplica.coreImageTransform(for: rot90))
        XCTAssertNotNil(OrientationPolicy.reframerAplica.coreImageTransform(for: rot90))
    }

    // MARK: OutputNaming (critério 24)

    func testCriterio24_nomesComZerosAEsquerda() {
        let ten = (1...10).map { OutputNaming.finalName(original: "video", index: $0, total: 10) }
        XCTAssertEqual(ten.first, "video_reel_01.mp4")
        XCTAssertEqual(ten.last, "video_reel_10.mp4")
        let many = (1...180).map { OutputNaming.finalName(original: "video", index: $0, total: 180) }
        XCTAssertEqual(many.first, "video_reel_001.mp4")
        XCTAssertEqual(many.last, "video_reel_180.mp4")
        XCTAssertEqual(Set(many).count, 180)
        // Mínimo de 2 dígitos também para 1–9 clipes.
        XCTAssertEqual(OutputNaming.finalName(original: "video", index: 1, total: 3), "video_reel_01.mp4")
    }

    func testSufixosEParciais() {
        XCTAssertEqual(OutputNaming.candidate(base: "v_reel_01", attempt: 0), "v_reel_01.mp4")
        XCTAssertEqual(OutputNaming.candidate(base: "v_reel_01", attempt: 2), "v_reel_01 (2).mp4")
        XCTAssertEqual(OutputNaming.partialName(forBase: "v_reel_01"), ".v_reel_01.partial.mp4")
        XCTAssertTrue(OutputNaming.isPartialFileName(".x.partial.mp4"))
        XCTAssertFalse(OutputNaming.isPartialFileName("x.partial.mp4"))
        XCTAssertFalse(OutputNaming.isPartialFileName(".x.mp4"))
    }

    // MARK: Estimativa de espaço (critério 25)

    func testCriterio25_estimativaDe6610560000Bytes() {
        XCTAssertEqual(OutputNaming.estimatedBytes(clipDurationsInSeconds: Array(repeating: 60, count: 10)),
                       6_610_560_000)
        XCTAssertEqual(OutputNaming.estimatedBytes(for: clipSegments(count: 10, framesEach: 1800)),
                       6_610_560_000)
        XCTAssertFalse(OutputNaming.hasEnoughSpace(required: 6_610_560_000, available: 6_610_559_999))
        XCTAssertTrue(OutputNaming.hasEnoughSpace(required: 6_610_560_000, available: 6_610_560_000))
    }

    // MARK: Preferences (6.6), com suíte injetada

    func testPreferencesComSuiteInjetada() throws {
        let (defaults, name) = TestDefaults.make()
        defer { TestDefaults.destroy(defaults, suiteName: name) }
        let prefs = Preferences(defaults: defaults)

        XCTAssertNil(prefs.destinationBookmark)
        XCTAssertEqual(prefs.defaultClipDuration, 60)
        XCTAssertEqual(prefs.defaultReframeMode, .webcamCentralizada)
        XCTAssertEqual(prefs.defaultReelCount, 1)
        XCTAssertTrue(prefs.partialRecords.isEmpty)

        defaults.set(ReframeMode.corteEsquerda.rawValue, forKey: "cortadorReels.defaultReframeMode")
        XCTAssertEqual(prefs.defaultReframeMode, .webcamCentralizada)

        prefs.destinationBookmark = Data([1, 2, 3])
        prefs.defaultClipDuration = 500
        prefs.defaultReframeMode = .fundoDesfocado
        prefs.defaultReelCount = 4
        let cameraCutout = WebcamCutout(centerX: 0.2, centerY: 0.42,
                                        sourceDiameterFraction: 0.3, outputDiameterFraction: 0.5,
                                        outputCenterX: 0.3, outputCenterY: 0.7,
                                        shape: .square, borderEnabled: true)
        prefs.defaultWebcamCutout = cameraCutout
        let captions = CaptionSettings(isEnabled: true, font: .menlo)
        prefs.defaultCaptionSettings = captions
        try prefs.updatePartialRecords {
            $0.append(PartialRecord(partialPath: "/tmp/.a.partial.mp4", folderBookmark: Data([9]), volumePath: nil))
        }

        let reopened = Preferences(defaults: defaults)
        XCTAssertEqual(reopened.destinationBookmark, Data([1, 2, 3]))
        XCTAssertEqual(reopened.defaultClipDuration, 180, "Limitado a 3...180")
        XCTAssertEqual(reopened.defaultReframeMode, .fundoDesfocado)
        XCTAssertEqual(reopened.defaultReelCount, 4)
        XCTAssertEqual(reopened.defaultWebcamCutout, cameraCutout)
        XCTAssertEqual(reopened.defaultCaptionSettings, captions)
        XCTAssertEqual(reopened.partialRecords.count, 1)

        reopened.defaultClipDuration = 1
        XCTAssertEqual(reopened.defaultClipDuration, 3)
    }

    func testSetDestinationAbreEscopoAntesDeCriarBookmark() throws {
        let (defaults, suiteName) = TestDefaults.make()
        defer { TestDefaults.destroy(defaults, suiteName: suiteName) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReelsCut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let bookmarks = ScopeCheckingBookmarkCoding()
        let destination = DestinationAccess(preferences: Preferences(defaults: defaults),
                                            bookmarks: bookmarks)
        try destination.setDestination(folder)

        XCTAssertTrue(bookmarks.bookmarkCreatedWithAccess)
        XCTAssertEqual(bookmarks.startCount, 1)
        XCTAssertEqual(bookmarks.stopCount, 1)
    }

    func testCurrentDestinationPreservaBookmarkQuandoAcessoNaoInicia() throws {
        let (defaults, suiteName) = TestDefaults.make()
        defer { TestDefaults.destroy(defaults, suiteName: suiteName) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReelsCut-ausente-\(UUID().uuidString)", isDirectory: true)
        let preferences = Preferences(defaults: defaults)
        let bookmark = try PathBookmarkCoding().makeBookmark(for: folder)
        preferences.destinationBookmark = bookmark
        let destination = DestinationAccess(preferences: preferences,
                                            bookmarks: ScopeCheckingBookmarkCoding(accessAvailable: false))

        XCTAssertEqual(destination.currentDestination(), .precisaEscolherPasta)
        XCTAssertEqual(preferences.destinationBookmark, bookmark)
    }

    // MARK: Estados (diagrama 6.4)

    func testTransicoesDoDiagrama() {
        let url = URL(fileURLWithPath: "/tmp/x.mp4")
        XCTAssertTrue(ClipState.naFila.canTransition(to: .processando))
        XCTAssertTrue(ClipState.naFila.canTransition(to: .cancelado))
        XCTAssertTrue(ClipState.processando.canTransition(to: .pronto(url)))
        XCTAssertTrue(ClipState.processando.canTransition(to: .falhou("x")))
        XCTAssertTrue(ClipState.processando.canTransition(to: .cancelado))
        XCTAssertTrue(ClipState.falhou("x").canTransition(to: .naFila))
        XCTAssertFalse(ClipState.pronto(url).canTransition(to: .cancelado))
        XCTAssertFalse(ClipState.cancelado.canTransition(to: .naFila))
        XCTAssertFalse(ClipState.naFila.canTransition(to: .pronto(url)))
    }
}
