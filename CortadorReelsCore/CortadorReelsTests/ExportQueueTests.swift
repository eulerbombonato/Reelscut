import XCTest
@testable import CortadorReelsCore

/// Critérios 20, 21, 22, 23, 25 e 26.
final class ExportQueueTests: XCTestCase {
    private var harnesses: [QueueHarness] = []

    override func tearDown() {
        harnesses.forEach { $0.tearDown() }
        harnesses = []
    }

    private func makeHarness(exporter: any ClipExporting = WritingClipExporter(),
                             renamer: FileRenaming = DarwinExclusiveRenamer(),
                             capacity: Int64 = Int64.max / 2) throws -> QueueHarness {
        let h = try QueueHarness(exporter: exporter, renamer: renamer, capacity: capacity)
        harnesses.append(h)
        return h
    }

    private func isReady(_ state: ClipState) -> Bool {
        if case .pronto = state { return true }
        return false
    }

    private func isFailed(_ state: ClipState) -> Bool {
        if case .falhou = state { return true }
        return false
    }

    // MARK: Critério 20 — falha no 2º de 3

    func testCriterio20_falhaNoSegundoDeTresERetryComExportadorReal() async throws {
        let h = try makeHarness(exporter: FailingClipExporter(failIndex: 1))
        let dir = try h.temp.subdirectory("fixtures")
        let source = try await FixtureGenerator.markers(width: 1920, height: 1080, frames: 270, in: dir, name: "video")
        let input = try await AssetInspector().validate(url: source)
        let segments = try Segmenter().segments(totalFrames: input.totalFrames, clipDurationSeconds: 3)
        XCTAssertEqual(segments.count, 3)

        try await h.queue.run(h.request(source: source, segments: segments, baseName: input.originalBaseName))
        var states = await h.queue.snapshot().clips.map(\.state)
        XCTAssertTrue(isReady(states[0]))
        XCTAssertTrue(isFailed(states[1]))
        XCTAssertTrue(isReady(states[2]))
        XCTAssertEqual(try h.partialsInFolder(), [], "A ExportQueue deveria ter apagado o parcial")
        XCTAssertTrue(h.registry.records.isEmpty)

        try await h.queue.retry(1, using: ClipExporter())
        states = await h.queue.snapshot().clips.map(\.state)
        XCTAssertTrue(isReady(states[1]), "Tentar de novo com o exportador real: \(states[1])")
        XCTAssertEqual(try h.partialsInFolder(), [])
        XCTAssertEqual(try h.filesInFolder(), ["video_reel_01.mp4", "video_reel_02.mp4", "video_reel_03.mp4"])
    }

    /// "Tentar de novo" é um início de exportação (6.4/6.5): checa o espaço do
    /// clipe reenviado e varre os parciais órfãos da pasta.
    func testCriterio20_tentarDeNovoChecaEspacoEVarreParciais() async throws {
        let h = try makeHarness(exporter: FailingClipExporter(failIndex: 0))
        try await h.queue.run(h.request(segments: clipSegments(count: 1, framesEach: 90)))
        var state = await h.queue.snapshot().clips.first?.state
        XCTAssertTrue(state.map(isFailed) ?? false)

        // Espaço insuficiente para o clipe reenviado: não começa, continua `falhou`.
        h.volumes.capacity = 1
        let writer = WritingClipExporter()
        do {
            try await h.queue.retry(0, using: writer)
            XCTFail("Deveria recusar por espaço insuficiente")
        } catch let error as ExportQueueError {
            guard case .espacoInsuficiente = error else { return XCTFail("Erro inesperado: \(error)") }
        }
        state = await h.queue.snapshot().clips.first?.state
        XCTAssertTrue(state.map(isFailed) ?? false, "Continua falhou: \(String(describing: state))")
        XCTAssertTrue(writer.recorder.indices.isEmpty, "O clipe não começou")

        // Com espaço: a varredura apaga o parcial órfão e o clipe fica pronto.
        h.volumes.capacity = Int64.max / 2
        let stray = h.folder.appendingPathComponent(".x.partial.mp4")
        try Data("órfão".utf8).write(to: stray)
        try await h.queue.retry(0, using: writer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path), "Varredura no reenvio")
        state = await h.queue.snapshot().clips.first?.state
        XCTAssertTrue(state.map(isReady) ?? false, "Pronto: \(String(describing: state))")
        XCTAssertEqual(try h.filesInFolder(), ["video_reel_01.mp4"])
    }

    // MARK: Critério 21 — cancelamento

    /// Primeiro erro de uma bomba: cancelWriting uma vez e as DUAS
    /// continuações retomadas, mesmo sem novo requestMediaDataWhenReady.
    func testCriterio21_primeiroErroDestravaAsDuasBombas() async throws {
        struct Simulated: Error {}
        let recorder = StopRecorder()
        let control = WriteControl(target: recorder)
        control.markWritingStarted()

        async let video = waitForPumpResume(control)
        async let audio = waitForPumpResume(control)
        try await waitUntil { control.pendingCount == 2 }

        control.fail(Simulated())
        let (videoError, audioError) = await (video, audio)
        XCTAssertTrue(videoError is Simulated, "\(String(describing: videoError))")
        XCTAssertTrue(audioError is Simulated, "\(String(describing: audioError))")
        XCTAssertTrue(control.firstFailure is Simulated)
        XCTAssertEqual(recorder.writes, 1)
        XCTAssertEqual(recorder.reads, 1)

        // Cancelar depois não chama cancelWriting de novo.
        control.cancel()
        control.abortWriting()
        XCTAssertEqual(recorder.writes, 1)
        XCTAssertTrue(control.isCancelled)
    }

    /// Cancelar destrava as duas bombas com CancellationError; bomba que se
    /// registra depois da parada é retomada na hora.
    func testCriterio21_cancelarDestravaAsBombas() async throws {
        let recorder = StopRecorder()
        let control = WriteControl(target: recorder)
        control.markWritingStarted()

        async let video = waitForPumpResume(control)
        async let audio = waitForPumpResume(control)
        try await waitUntil { control.pendingCount == 2 }

        control.cancel()
        let (videoError, audioError) = await (video, audio)
        XCTAssertTrue(videoError is CancellationError)
        XCTAssertTrue(audioError is CancellationError)
        XCTAssertEqual(recorder.writes, 1)

        let late = await waitForPumpResume(control)
        XCTAssertTrue(late is CancellationError, "Registro tardio retomado na hora")
    }

    /// Depois de beginFinishing, o cancelamento externo não chama cancelWriting
    /// (não concorre com finishWriting).
    func testCriterio21_cancelarDuranteFinalizacaoNaoChamaCancelWriting() {
        let recorder = StopRecorder()
        let control = WriteControl(target: recorder)
        control.markWritingStarted()
        XCTAssertTrue(control.beginFinishing())
        control.cancel()
        XCTAssertEqual(recorder.writes, 0)
        XCTAssertTrue(control.isCancelled)
    }

    func testCriterio21_cancelamentoMantemOPrimeiroEApagaParciais() async throws {
        let h = try makeHarness(exporter: BlockingClipExporter())
        let queue = h.queue
        let request = h.request(segments: clipSegments(count: 3, framesEach: 90))
        let run = Task { try await queue.run(request) }

        let secondPartial = h.folder.appendingPathComponent(
            OutputNaming.partialName(forBase: OutputNaming.baseName(original: "video", index: 2, total: 3)))
        try await waitUntil {
            let clips = await queue.snapshot().clips
            guard clips.count == 3 else { return false }
            return self.isReady(clips[0].state) && clips[1].state == .processando
                && FileManager.default.fileExists(atPath: secondPartial.path)
        }

        await queue.cancelAll()
        try await run.value

        let states = await queue.snapshot().clips.map(\.state)
        XCTAssertTrue(isReady(states[0]), "O 1º permanece")
        XCTAssertEqual(states[1], .cancelado)
        XCTAssertEqual(states[2], .cancelado)
        XCTAssertEqual(try h.partialsInFolder(), [])
        XCTAssertEqual(try h.filesInFolder(), ["video_reel_01.mp4"])
        XCTAssertTrue(h.registry.records.isEmpty)
    }

    // MARK: Critério 22 — parciais órfãos

    func testCriterio22_parcialDeSessaoAnteriorComPastaAcessivelEhApagado() throws {
        let h = try makeHarness()
        let partial = h.folder.appendingPathComponent(".video_reel_01.partial.mp4")
        try h.registry.register(partialURL: partial, folderBookmark: h.folderBookmark)
        try Data("sessão anterior".utf8).write(to: partial)

        // Nova "abertura do app": novo registry sobre as mesmas preferências.
        let nextLaunch = PartialRegistry(preferences: h.preferences, bookmarks: h.bookmarks, volumes: h.volumes)
        let report = try nextLaunch.processOnLaunch()
        XCTAssertEqual(report.apagados, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertTrue(nextLaunch.records.isEmpty)
    }

    func testCriterio22_volumeNaoMontadoMantemEPastaInexistenteDescarta() throws {
        let h = try makeHarness()
        let other = try h.temp.subdirectory("disco-externo")
        let otherBookmark = try h.bookmarks.makeBookmark(for: other)
        let partial = other.appendingPathComponent(".video_reel_01.partial.mp4")
        try h.registry.register(partialURL: partial, folderBookmark: otherBookmark)

        h.volumes.mounted = false
        try h.registry.processOnLaunch()
        XCTAssertEqual(h.registry.records.count, 1, "Volume não montado: registro mantido")
        XCTAssertEqual(h.registry.records.first?.launchCount, 1)

        h.volumes.mounted = true
        try FileManager.default.removeItem(at: other)
        let report = try h.registry.processOnLaunch()
        XCTAssertEqual(report.descartados, 1)
        XCTAssertTrue(h.registry.records.isEmpty, "Volume montado e pasta inexistente: descartado")
    }

    func testCriterio22_registroQueSobreviveA10AberturasEhDescartado() throws {
        let h = try makeHarness()
        try h.registry.register(partialURL: h.folder.appendingPathComponent(".video_reel_01.partial.mp4"),
                                folderBookmark: h.folderBookmark)
        h.volumes.mounted = false
        for launch in 1...9 {
            try h.registry.processOnLaunch()
            XCTAssertEqual(h.registry.records.count, 1, "Abertura \(launch)")
        }
        try h.registry.processOnLaunch()
        XCTAssertTrue(h.registry.records.isEmpty, "Descartado na 10ª abertura")
    }

    /// Volume indeterminado pelo sistema: o registro grava o volume deduzido do
    /// caminho, e "volume não montado" continua sendo decidido corretamente.
    func testCriterio22_volumeIndeterminadoEhGravadoEDecidido() throws {
        let h = try makeHarness()
        let inspector = UndeterminedVolumeInspector(mountedPaths: ["/"])
        let registry = PartialRegistry(preferences: h.preferences, bookmarks: h.bookmarks, volumes: inspector)
        let external = URL(fileURLWithPath: "/Volumes/CortadorReelsDiscoAusente/pasta", isDirectory: true)
        let bookmark = try h.bookmarks.makeBookmark(for: external)
        try registry.register(partialURL: external.appendingPathComponent(".video_reel_01.partial.mp4"),
                              folderBookmark: bookmark)
        XCTAssertEqual(registry.records.first?.volumePath, "/Volumes/CortadorReelsDiscoAusente")

        let report = try registry.processOnLaunch()
        XCTAssertEqual(report.mantidos, 1, "Volume não montado: mantido")
        XCTAssertEqual(registry.records.count, 1)

        XCTAssertEqual(PartialRegistry.fallbackVolumePath(forPath: "/Users/x/Movies"), "/")
        XCTAssertEqual(PartialRegistry.fallbackVolumePath(forPath: "/Volumes/SSD/a/b"), "/Volumes/SSD")
    }

    func testCriterio22_parcialNaoRegistradoEhApagadoNaProximaExportacao() async throws {
        let h = try makeHarness()
        let stray = h.folder.appendingPathComponent(".x.partial.mp4")
        try Data("órfão".utf8).write(to: stray)

        try await h.queue.run(h.request(segments: clipSegments(count: 1, framesEach: 90)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))
        XCTAssertEqual(try h.filesInFolder(), ["video_reel_01.mp4"])
    }

    // MARK: Critério 23 — finalização exclusiva

    private func assertEightConcurrentFinalizations(renamer: FileRenaming,
                                                    file: StaticString = #filePath, line: UInt = #line) async throws {
        let h = try makeHarness(renamer: renamer)
        let folder = h.folder
        let queue = h.queue
        let base = "video_reel_01"
        let existing = folder.appendingPathComponent("\(base).mp4")
        try Data("arquivo existente".utf8).write(to: existing)
        let hashBefore = try FrameProbe.sha256(existing)

        var partials: [URL] = []
        for i in 0..<8 {
            let p = folder.appendingPathComponent(".p\(i).partial.mp4")
            try Data("parcial \(i)".utf8).write(to: p)
            partials.append(p)
        }

        let results = try await withThrowingTaskGroup(of: URL.self) { group -> [URL] in
            for p in partials {
                group.addTask { try await queue.finalizeClip(partialURL: p, base: base, folder: folder) }
            }
            var urls: [URL] = []
            for try await url in group { urls.append(url) }
            return urls
        }

        let names = Set(results.map(\.lastPathComponent))
        XCTAssertEqual(names.count, 8, "Sufixos distintos", file: file, line: line)
        XCTAssertFalse(names.contains(existing.lastPathComponent), file: file, line: line)
        XCTAssertEqual(try FrameProbe.sha256(existing), hashBefore, "Arquivo existente alterado", file: file, line: line)
        XCTAssertEqual(try h.partialsInFolder(), [], file: file, line: line)
        XCTAssertEqual(try h.filesInFolder().count, 9, file: file, line: line)
    }

    func testCriterio23_oitoFinalizacoesSimultaneas() async throws {
        try await assertEightConcurrentFinalizations(renamer: DarwinExclusiveRenamer())
    }

    func testCriterio23_fallbackENOTSUP() async throws {
        try await assertEightConcurrentFinalizations(renamer: StubRenamer(mode: .enotsup))
    }

    func testCriterio23_outroErroLevaAFalhou() async throws {
        let h = try makeHarness(renamer: StubRenamer(mode: .failure(.EIO)))
        try await h.queue.run(h.request(segments: clipSegments(count: 1, framesEach: 90)))
        let state = await h.queue.snapshot().clips.first?.state
        XCTAssertTrue(state.map(isFailed) ?? false, "Esperava falhou: \(String(describing: state))")
        XCTAssertEqual(try h.filesInFolder(), [], "Nada é gravado nem sobrescrito")
    }

    // MARK: Critério 25 — espaço insuficiente

    func testCriterio25_espacoInsuficienteNaoComeca() async throws {
        let exporter = WritingClipExporter()
        let h = try makeHarness(exporter: exporter, capacity: 6_610_559_999)
        do {
            try await h.queue.run(h.request(segments: clipSegments(count: 10, framesEach: 1800)))
            XCTFail("Deveria recusar por espaço insuficiente")
        } catch let error as ExportQueueError {
            XCTAssertEqual(error, .espacoInsuficiente(necessario: 6_610_560_000, disponivel: 6_610_559_999))
            XCTAssertTrue(error.errorDescription?.contains("necessário") ?? false)
            XCTAssertTrue(error.errorDescription?.contains("disponível") ?? false)
        }
        XCTAssertTrue(exporter.recorder.indices.isEmpty, "Nenhum clipe começou")
        let snapshot = await h.queue.snapshot()
        XCTAssertTrue(snapshot.clips.isEmpty)
        XCTAssertEqual(try h.filesInFolder(), [])
    }

    // MARK: Critério 26 — original intacto

    func testCriterio26_originalComMesmoSHA256() async throws {
        let h = try makeHarness(exporter: ClipExporter())
        let dir = try h.temp.subdirectory("fixtures")
        let source = try await FixtureGenerator.videoWithAudio(AudioFixtureSpec(layout: .stereo, duration: 6),
                                                               videoSeconds: 6, in: dir, name: "original")
        let before = try FrameProbe.sha256(source)
        let clips = try await RealExport.run(source: source, clipSeconds: 3, mode: .fundoDesfocado, harness: h)
        XCTAssertEqual(clips.count, 2)
        XCTAssertEqual(try FrameProbe.sha256(source), before)
    }

    func testClipExporterQueimaCueAtivaNoQuadro() async throws {
        let temp = try TempDirectory()
        defer { temp.remove() }
        let dir = try temp.subdirectory("captions")
        let source = try await FixtureGenerator.videoWithAudio(
            AudioFixtureSpec(layout: .stereo, duration: 3),
            videoSeconds: 3,
            in: dir,
            name: "source")
        let segment = ClipSegment(index: 0, frameStart: 0, frameCount: 90)
        let exporter = ClipExporter()
        let plainURL = dir.appendingPathComponent("plain.mp4")
        let captionedURL = dir.appendingPathComponent("captioned.mp4")

        try await exporter.export(source: source, segment: segment, mode: .corteCentral,
                                  webcamCutout: .default, captionSettings: .default,
                                  captionCues: [], to: plainURL, progress: { _ in })
        try await exporter.export(source: source, segment: segment, mode: .corteCentral,
                                  webcamCutout: .default,
                                  captionSettings: CaptionSettings(isEnabled: true),
                                  captionCues: [CaptionCue(startFrame: 0, endFrame: 90, text: "TESTE")],
                                  to: captionedURL, progress: { _ in })

        let plainReadout = try await FrameProbe.readVideo(plainURL)
        let captionedReadout = try await FrameProbe.readVideo(captionedURL)
        let plainFrame = try XCTUnwrap(plainReadout.first)
        let captionedFrame = try XCTUnwrap(captionedReadout.first)
        var changedPixels = 0
        for y in 0..<min(plainFrame.height, captionedFrame.height) {
            for x in 0..<min(plainFrame.width, captionedFrame.width) {
                let plain = Int(plainFrame.y[y * plainFrame.yStride + x])
                let captioned = Int(captionedFrame.y[y * captionedFrame.yStride + x])
                if abs(plain - captioned) > 12 { changedPixels += 1 }
            }
        }
        XCTAssertGreaterThan(changedPixels, 100, "A legenda precisa aparecer nos quadros exportados.")
    }
}
