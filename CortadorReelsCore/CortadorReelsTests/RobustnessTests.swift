import XCTest
import CoreImage
import CoreMedia
@testable import CortadorReelsCore
@testable import CortadorReelsViewModels

/// Fatia 1.1 (IDEIA.md v8, 6.7): critérios 29–33, 35 e 36, sem mídia.
/// (O acesso durante a fila, do critério 32, está em ViewModelAccessTests.)
final class RobustnessTests: XCTestCase {
    private var harnesses: [QueueHarness] = []

    override func tearDown() {
        harnesses.forEach { $0.tearDown() }
        harnesses = []
    }

    private func makeHarness(exporter: any ClipExporting,
                             volumes: StubVolumeInspector? = nil,
                             maxConcurrent: Int? = nil,
                             availability: StubAvailability = StubAvailability(),
                             thermal: StubThermalState = StubThermalState(),
                             activity: CountingActivity = CountingActivity()) throws -> QueueHarness {
        let h = try QueueHarness(exporter: exporter, volumes: volumes, maxConcurrent: maxConcurrent,
                                 availability: availability, thermal: thermal, activity: activity)
        harnesses.append(h)
        return h
    }

    private func states(_ h: QueueHarness) async -> [ClipState] {
        await h.queue.snapshot().clips.map(\.state)
    }

    private func isReady(_ state: ClipState) -> Bool {
        if case .pronto = state { return true }
        return false
    }

    private func failureMessage(_ state: ClipState) -> String? {
        if case let .falhou(message) = state { return message }
        return nil
    }

    // MARK: Critério 29 — paralelismo adaptativo

    func testParametrosDeRobustezNoPerfil() {
        let p = ExportProfile.reels
        XCTAssertEqual(p.maxInputDimension, 8192)
        XCTAssertEqual(p.reducedConcurrencyPixelArea, 8_294_400)
        XCTAssertEqual(p.reducedConcurrentClips, 1)
        XCTAssertEqual(p.maxConcurrentClips, 2)
        XCTAssertEqual(p.remainingTimeWindow, 20)
        XCTAssertEqual(p.remainingTimeMinimumSpan, 2)
    }

    func testCriterio29_funcaoPura() {
        let k4 = 3840 * 2160
        XCTAssertEqual(ConcurrencyPolicy.maxConcurrentClips(pixelArea: k4, thermalState: .nominal), 2)
        XCTAssertEqual(ConcurrencyPolicy.maxConcurrentClips(pixelArea: k4, thermalState: .fair), 2)
        XCTAssertEqual(ConcurrencyPolicy.maxConcurrentClips(pixelArea: k4 + 1, thermalState: .nominal), 1)
        XCTAssertEqual(ConcurrencyPolicy.maxConcurrentClips(pixelArea: 7680 * 4320, thermalState: .nominal), 1)
        XCTAssertEqual(ConcurrencyPolicy.maxConcurrentClips(pixelArea: nil, thermalState: .nominal), 2)
        for area in [nil, 1920 * 1080, k4, 7680 * 4320] {
            XCTAssertEqual(ConcurrencyPolicy.maxConcurrentClips(pixelArea: area, thermalState: .serious), 1)
            XCTAssertEqual(ConcurrencyPolicy.maxConcurrentClips(pixelArea: area, thermalState: .critical), 1)
        }
    }

    private func probeExporter(_ probe: ConcurrencyProbe,
                               delays: [Int: UInt64] = [:],
                               onFinish: @escaping @Sendable (Int) -> Void = { _ in }) -> ClosureClipExporter {
        ClosureClipExporter { segment, partial, progress in
            probe.start(segment.index)
            defer { probe.finish(segment.index) }
            try Data("parcial \(segment.index)".utf8).write(to: partial)
            try await Task.sleep(nanoseconds: delays[segment.index] ?? 100_000_000)
            progress(1)
            onFinish(segment.index)
        }
    }

    func testCriterio29_filaRespeitaAreaDaEntrada() async throws {
        for (area, expected) in [(1920 * 1080, 2), (7680 * 4320, 1)] {
            let probe = ConcurrencyProbe()
            let h = try makeHarness(exporter: probeExporter(probe))
            try await h.queue.run(h.request(segments: clipSegments(count: 4, framesEach: 90), pixelArea: area))
            XCTAssertEqual(probe.maxObserved, expected, "Área \(area)")
            let all = await states(h)
            XCTAssertTrue(all.allSatisfy(isReady), "Área \(area): \(all)")
        }
    }

    func testCriterio29_estadoTermicoReavaliadoEntreClipes() async throws {
        let probe = ConcurrencyProbe()
        let thermal = StubThermalState(.nominal)
        // Clipe 0 curto (50 ms) e clipe 1 longo (400 ms): o 0 termina enquanto
        // o 1 roda e, ao terminar, o estado passa a sério.
        let exporter = probeExporter(probe, delays: [0: 50_000_000, 1: 400_000_000]) { index in
            if index == 0 { thermal.thermalState = .serious }
        }
        let h = try makeHarness(exporter: exporter, thermal: thermal)
        try await h.queue.run(h.request(segments: clipSegments(count: 4, framesEach: 90), pixelArea: 1920 * 1080))

        XCTAssertEqual(probe.overlap(0), 2, "Antes do aquecimento, 2 em paralelo")
        XCTAssertEqual(probe.overlap(2), 1, "Clipe 2 iniciado depois de .serious não roda em paralelo")
        XCTAssertEqual(probe.overlap(3), 1, "Clipe 3 iniciado depois de .serious não roda em paralelo")
        let all = await states(h)
        XCTAssertTrue(all.allSatisfy(isReady), "\(all)")
    }

    // MARK: Critério 30 — atividade do sistema

    func testCriterio30_opcoesDaAtividade() {
        XCTAssertEqual(SystemActivity.options, [.userInitiated, .idleSystemSleepDisabled])
        XCTAssertTrue(SystemActivity.options.contains(.idleSystemSleepDisabled))
    }

    func testCriterio30_umBeginEUmEndPorRodada() async throws {
        // Fim normal; durante a exportação a atividade está aberta.
        let activity = CountingActivity()
        let openDuringExport = CallRecorder()
        let exporter = ClosureClipExporter { segment, partial, progress in
            if activity.begins == 1 && activity.ends == 0 { openDuringExport.record(segment.index) }
            try Data("ok".utf8).write(to: partial)
            progress(1)
        }
        let h = try makeHarness(exporter: exporter, activity: activity)
        try await h.queue.run(h.request(segments: clipSegments(count: 2, framesEach: 90)))
        XCTAssertEqual(activity.begins, 1)
        XCTAssertEqual(activity.ends, 1)
        XCTAssertEqual(openDuringExport.indices.sorted(), [0, 1], "Atividade aberta durante os clipes")

        // Com falha de um clipe (mesmo comportamento do FailingClipExporter,
        // mas verificando a atividade aberta DENTRO de cada clipe).
        let failing = CountingActivity()
        let openDuringFailing = CallRecorder()
        let failingExporter = ClosureClipExporter { segment, partial, progress in
            if failing.begins == 1 && failing.ends == 0 { openDuringFailing.record(segment.index) }
            try Data("parcial \(segment.index)".utf8).write(to: partial)
            progress(0.5)
            if segment.index == 0 { throw FailingClipExporter.Simulated() }
            progress(1)
        }
        let hf = try makeHarness(exporter: failingExporter, activity: failing)
        try await hf.queue.run(hf.request(segments: clipSegments(count: 2, framesEach: 90)))
        XCTAssertEqual(failing.begins, 1)
        XCTAssertEqual(failing.ends, 1)
        XCTAssertEqual(openDuringFailing.indices.sorted(), [0, 1],
                       "Falha: atividade aberta (begins 1, ends 0) durante os clipes")

        // Com cancelamento (mesmo comportamento do BlockingClipExporter).
        let cancelled = CountingActivity()
        let openDuringCancelled = CallRecorder()
        let blockingExporter = ClosureClipExporter { segment, partial, progress in
            if cancelled.begins == 1 && cancelled.ends == 0 { openDuringCancelled.record(segment.index) }
            try Data("parcial \(segment.index)".utf8).write(to: partial)
            if segment.index == 0 {
                progress(1)
                return
            }
            while true {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        let hc = try makeHarness(exporter: blockingExporter, activity: cancelled)
        let queue = hc.queue
        let request = hc.request(segments: clipSegments(count: 3, framesEach: 90))
        let run = Task { try await queue.run(request) }
        try await waitUntil {
            await queue.snapshot().clips.contains { $0.state == .processando && $0.id > 0 }
        }
        XCTAssertEqual(cancelled.ends, 0, "Ainda em andamento")
        await queue.cancelAll()
        try await run.value
        XCTAssertEqual(cancelled.begins, 1)
        XCTAssertEqual(cancelled.ends, 1)
        let started = openDuringCancelled.indices.sorted()
        XCTAssertTrue(started.contains(0) && started.contains { $0 > 0 }, "\(started)")
        XCTAssertEqual(started, blockingExporter.recorder.indices.sorted(),
                       "Cancelamento: atividade aberta (begins 1, ends 0) em todo clipe iniciado")
    }

    // MARK: Critério 31 — espaço em disco durante a exportação

    func testCriterio31_recheckAntesDeCadaClipe() async throws {
        let volumes = StubVolumeInspector()
        let exporter = ClosureClipExporter { segment, partial, progress in
            try Data("clipe \(segment.index)".utf8).write(to: partial)
            progress(1)
            // O disco "enche" depois do 1º clipe.
            if segment.index == 0 { volumes.capacity = 1 }
        }
        let h = try makeHarness(exporter: exporter, volumes: volumes, maxConcurrent: 1)
        try await h.queue.run(h.request(segments: clipSegments(count: 3, framesEach: 90)))

        let all = await states(h)
        XCTAssertTrue(isReady(all[0]), "\(all[0])")
        for i in 1...2 {
            let message = failureMessage(all[i]) ?? ""
            XCTAssertTrue(message.contains("Espaço insuficiente"), "Clipe \(i): \(all[i])")
        }
        XCTAssertEqual(exporter.recorder.indices, [0], "O exportador não é chamado sem espaço")
        XCTAssertEqual(try h.partialsInFolder(), [])
        XCTAssertEqual(try h.filesInFolder(), ["video_reel_01.mp4"])
    }

    func testCriterio31_discoCheioNaGravacao() async throws {
        let errors: [(String, Error)] = [
            ("POSIX ENOSPC", POSIXError(.ENOSPC)),
            ("AVError.diskFull", NSError(domain: "AVFoundationErrorDomain", code: -11807)),
            ("NSFileWriteOutOfSpaceError", NSError(domain: NSCocoaErrorDomain, code: 640)),
            ("subjacente", NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue))
            ]))
        ]
        // Ramo 1: depois da falha o espaço livre já cobre a estimativa → mensagem
        // própria, sem "necessário X, disponível Y" contraditório.
        for (label, thrown) in errors {
            let box = ErrorBox(thrown)
            let exporter = ClosureClipExporter { segment, partial, _ in
                try Data("parcial".utf8).write(to: partial)
                throw box.error
            }
            let h = try makeHarness(exporter: exporter)
            try await h.queue.run(h.request(segments: clipSegments(count: 1, framesEach: 90)))
            let state = await states(h).first
            let message = state.flatMap(failureMessage) ?? ""
            XCTAssertTrue(message.hasPrefix(ExportQueueError.discoCheioDuranteGravacao.errorDescription ?? "-"),
                          "\(label): \(String(describing: state))")
            XCTAssertTrue(message.contains("O disco ficou cheio durante a gravação"), label)
            XCTAssertFalse(message.contains("necessário"), label)
            XCTAssertFalse(message.contains("disponível"), label)
            XCTAssertEqual(try h.partialsInFolder(), [], label)
            XCTAssertEqual(try h.filesInFolder(), [], label)
            XCTAssertTrue(h.registry.records.isEmpty, label)
        }

        // Ramo 2: o espaço livre continua abaixo da estimativa → "Espaço
        // insuficiente… necessário X, disponível Y".
        for (label, thrown) in errors {
            let box = ErrorBox(thrown)
            let volumes = StubVolumeInspector()
            let exporter = ClosureClipExporter { segment, partial, _ in
                try Data("parcial".utf8).write(to: partial)
                volumes.capacity = 1 // o disco encheu de fato
                throw box.error
            }
            let h = try makeHarness(exporter: exporter, volumes: volumes)
            try await h.queue.run(h.request(segments: clipSegments(count: 1, framesEach: 90)))
            let state = await states(h).first
            let message = state.flatMap(failureMessage) ?? ""
            XCTAssertTrue(message.contains("Espaço insuficiente"), "\(label): \(String(describing: state))")
            XCTAssertTrue(message.contains("necessário"), label)
            XCTAssertTrue(message.contains("disponível"), label)
            XCTAssertEqual(try h.partialsInFolder(), [], label)
            XCTAssertEqual(try h.filesInFolder(), [], label)
            XCTAssertTrue(h.registry.records.isEmpty, label)
        }
    }

    func testCriterio31_classificadorDeDiscoCheio() {
        XCTAssertTrue(IOErrorClassifier.isOutOfSpace(POSIXError(.ENOSPC)))
        XCTAssertTrue(IOErrorClassifier.isOutOfSpace(POSIXError(.EDQUOT)))
        XCTAssertTrue(IOErrorClassifier.isOutOfSpace(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)))
        XCTAssertTrue(IOErrorClassifier.isOutOfSpace(NSError(domain: "AVFoundationErrorDomain", code: -11807)))
        XCTAssertFalse(IOErrorClassifier.isOutOfSpace(POSIXError(.EIO)))
        XCTAssertFalse(IOErrorClassifier.isOutOfSpace(NSError(domain: "AVFoundationErrorDomain", code: -11800)))
        XCTAssertFalse(IOErrorClassifier.isOutOfSpace(ClipExportError.gravacaoFalhou))
    }

    // MARK: Critério 32 — origem e destino indisponíveis

    func testCriterio32_origemOuDestinoSomemDepoisDoPrimeiroClipe() async throws {
        for target in ["origem", "destino"] {
            let availability = StubAvailability()
            let marker = URLBox()
            let exporter = ClosureClipExporter { segment, partial, progress in
                try Data("clipe \(segment.index)".utf8).write(to: partial)
                progress(1)
                if segment.index == 0, let url = marker.url { availability.markUnavailable(url) }
            }
            let h = try makeHarness(exporter: exporter, maxConcurrent: 1, availability: availability)
            marker.url = target == "origem" ? h.defaultSource : h.folder
            try await h.queue.run(h.request(segments: clipSegments(count: 3, framesEach: 90)))

            let expected = target == "origem" ? ExportQueueError.origemIndisponivel : .destinoIndisponivel
            let all = await states(h)
            XCTAssertTrue(isReady(all[0]), "\(target): \(all[0])")
            for i in 1...2 {
                XCTAssertEqual(failureMessage(all[i]), expected.errorDescription, "\(target), clipe \(i)")
            }
            XCTAssertEqual(exporter.recorder.indices, [0], target)
            XCTAssertEqual(try h.partialsInFolder(), [], target)
        }
    }

    func testCriterio32_erroDuranteAGravacaoComOrigemSumidaNaoTrava() async throws {
        let availability = StubAvailability()
        struct ReadFailed: Error {}
        let marker = URLBox()
        let exporter = ClosureClipExporter { _, partial, _ in
            try Data("parcial".utf8).write(to: partial)
            // Espera o "disco" sumir e falha como o leitor falharia.
            while let url = marker.url, availability.isAvailable(url) {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw ReadFailed()
        }
        let h = try makeHarness(exporter: exporter, availability: availability)
        marker.url = h.defaultSource
        let queue = h.queue
        let request = h.request(segments: clipSegments(count: 1, framesEach: 90))
        let source = h.defaultSource
        Task {
            try await Task.sleep(nanoseconds: 100_000_000)
            availability.markUnavailable(source)
        }
        try await withTimeout(seconds: 10) { try await queue.run(request) }
        let state = await states(h).first
        XCTAssertEqual(state.flatMap(failureMessage), ExportQueueError.origemIndisponivel.errorDescription)
        XCTAssertEqual(try h.partialsInFolder(), [])
    }

    func testSystemResourceAvailabilityDetectaArquivoRemovido() throws {
        let h = try makeHarness(exporter: WritingClipExporter())
        let file = h.temp.url.appendingPathComponent("existe.bin")
        try Data("x".utf8).write(to: file)
        let real = SystemResourceAvailability()
        XCTAssertTrue(real.isAvailable(file))
        XCTAssertTrue(real.isAvailable(h.folder))
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(real.isAvailable(file))
        XCTAssertFalse(real.isAvailable(URL(fileURLWithPath: "/Volumes/CortadorReelsDiscoAusente/video.mov")))
    }

    // MARK: Critério 33 — clipe incompleto (N1)

    func testCriterio33_alimentadorComFonteCurtaGravaMenosEVerificacaoReprova() throws {
        let n = 30
        let short = FakeSampleSource(available: n - 5)
        let sink = CountingSink()
        let feeder = VideoFrameFeeder(source: short, sink: sink, writerError: { nil }, frameCount: n,
                                      windowStart: .zero, timescale: 30, progress: { _ in })
        while try feeder.appendNext() {}
        XCTAssertEqual(feeder.written, n - 5)
        XCTAssertEqual(sink.appended.count, n - 5)
        XCTAssertThrowsError(try ClipCompletion.verify(expectedFrames: n, writtenFrames: feeder.written,
                                                       audioComplete: true)) {
            XCTAssertEqual($0 as? ClipExportError, .clipeIncompleto(esperado: n, gravado: n - 5))
        }

        // Fonte com quadros de sobra: grava exatamente N e para de ler.
        let long = FakeSampleSource(available: n + 10)
        let feeder2 = VideoFrameFeeder(source: long, sink: CountingSink(), writerError: { nil }, frameCount: n,
                                       windowStart: .zero, timescale: 30, progress: { _ in })
        while try feeder2.appendNext() {}
        XCTAssertEqual(feeder2.written, n)
        XCTAssertTrue(feeder2.reachedLimit)
        XCTAssertEqual(long.pulled, n, "Nenhum quadro pedido depois do limite")
        XCTAssertNoThrow(try ClipCompletion.verify(expectedFrames: n, writtenFrames: feeder2.written,
                                                   audioComplete: true))
        XCTAssertThrowsError(try ClipCompletion.verify(expectedFrames: n, writtenFrames: feeder2.written,
                                                       audioComplete: false))
    }

    func testCriterio33_audioSemOrigemCompletaExatamente() throws {
        let profile = ExportProfile.reels
        let frames = 30
        let feeder = try AudioClipFeeder(output: nil, windowStart: .zero,
                                         totalSamples: frames * profile.audioSamplesPerFrame, profile: profile)
        var samples = 0
        while let buffer = try feeder.nextBuffer() {
            samples += CMSampleBufferGetNumSamples(buffer)
        }
        XCTAssertTrue(feeder.isFinished)
        XCTAssertEqual(samples, frames * 1600)
    }

    func testCriterio33_exportadorQueLancaClipeIncompletoNaoPromoveParcial() async throws {
        let incomplete = ClipExportError.clipeIncompleto(esperado: 90, gravado: 85)
        let exporter = ClosureClipExporter { _, partial, _ in
            try Data("parcial".utf8).write(to: partial)
            throw incomplete
        }
        let h = try makeHarness(exporter: exporter)
        try await h.queue.run(h.request(segments: clipSegments(count: 1, framesEach: 90)))
        let state = await states(h).first
        XCTAssertEqual(state.flatMap(failureMessage), incomplete.errorDescription)
        XCTAssertTrue(incomplete.errorDescription?.contains("85 de 90") ?? false)
        XCTAssertEqual(try h.partialsInFolder(), [])
        XCTAssertEqual(try h.filesInFolder(), [])
    }

    /// N1: cancelReading só depois de startReading; finishReading uma vez.
    func testCriterio33_cancelReadingSoDepoisDeStartReading() {
        let before = StopRecorder()
        let early = WriteControl(target: before)
        early.cancel()
        early.abortWriting()
        early.finishReading()
        XCTAssertEqual(before.reads, 0, "Sem startReading, nenhum cancelReading")
        XCTAssertEqual(before.writes, 0)

        let after = StopRecorder()
        let normal = WriteControl(target: after)
        normal.markReadingStarted()
        normal.markWritingStarted()
        XCTAssertTrue(normal.beginFinishing())
        normal.finishReading()
        normal.finishReading()
        normal.abortWriting()
        XCTAssertEqual(after.reads, 1, "cancelReading uma única vez")
    }

    // MARK: Critério 35 — tempo restante

    func testCriterio35_estimativaPorMediaMovel() {
        var e = RemainingTimeEstimator(window: 20, minimumSpan: 2)
        XCTAssertNil(e.remainingSeconds, "Sem amostras")
        e.add(time: 0, doneFrames: 0, remainingFrames: 900)
        e.add(time: 1, doneFrames: 30, remainingFrames: 870)
        XCTAssertNil(e.remainingSeconds, "Menos de 2 s de amostras")

        e = RemainingTimeEstimator(window: 20, minimumSpan: 2)
        var done = 0.0
        for t in 0...10 {
            e.add(time: Double(t), doneFrames: done, remainingFrames: 900)
            done += 30
        }
        XCTAssertEqual(e.rate ?? 0, 30, accuracy: 1e-9)
        XCTAssertEqual(e.remainingSeconds ?? -1, 30, accuracy: 1)

        // Taxa muda de 30 para 60 quadros/s: depois de uma janela inteira, 60 ±5%.
        var t = 11.0
        for _ in 0..<20 {
            done += 60
            e.add(time: t, doneFrames: done, remainingFrames: 1200)
            t += 1
        }
        XCTAssertEqual(e.rate ?? 0, 60, accuracy: 3)
        XCTAssertEqual(e.remainingSeconds ?? -1, 20, accuracy: 1)

        // Progresso que volta a zero (nova rodada) reinicia.
        e.add(time: t, doneFrames: 0, remainingFrames: 900)
        XCTAssertNil(e.remainingSeconds)
        XCTAssertEqual(e.samples.count, 1)
    }

    func testCriterio35_formatacao() {
        XCTAssertEqual(RemainingTimeEstimator.format(seconds: 42), "42 s")
        XCTAssertEqual(RemainingTimeEstimator.format(seconds: 75), "1 min 15 s")
        XCTAssertEqual(RemainingTimeEstimator.format(seconds: 3725), "1 h 2 min")
        XCTAssertEqual(RemainingTimeEstimator.format(seconds: 0), "0 s")
    }

    func testCriterio35_trabalhoDoSnapshot() {
        let clips = [
            ClipJob(id: 0, segment: ClipSegment(index: 0, frameStart: 0, frameCount: 100), state: .pronto(URL(fileURLWithPath: "/tmp/a.mp4")), progress: 1),
            ClipJob(id: 1, segment: ClipSegment(index: 1, frameStart: 100, frameCount: 100), state: .processando, progress: 0.25),
            ClipJob(id: 2, segment: ClipSegment(index: 2, frameStart: 200, frameCount: 100), state: .naFila, progress: 0)
        ]
        let snapshot = QueueSnapshot(clips: clips, overallProgress: 0, isRunning: true)
        XCTAssertEqual(snapshot.doneFrames, 125, accuracy: 1e-9)
        XCTAssertEqual(snapshot.remainingFrames, 175, accuracy: 1e-9)
    }

    /// O view model mostra o tempo restante com relógio injetado.
    @MainActor
    func testCriterio35_viewModelMostraTempoRestante() throws {
        let h = try makeHarness(exporter: WritingClipExporter())
        let clock = ClockBox()
        let env = try ViewModelEnvironment(harness: h, now: { clock.now })
        let vm = env.viewModel
        func snapshot(_ progress: Double) -> QueueSnapshot {
            QueueSnapshot(clips: [ClipJob(id: 0, segment: ClipSegment(index: 0, frameStart: 0, frameCount: 900),
                                          state: .processando, progress: progress)],
                          overallProgress: progress, isRunning: true)
        }
        clock.now = 100
        vm.apply(snapshot(0))
        XCTAssertNil(vm.remainingTimeText)
        clock.now = 110
        vm.apply(snapshot(300.0 / 900)) // 30 quadros/s, 600 restantes → 20 s
        XCTAssertEqual(vm.remainingTimeText, "20 s")
        vm.apply(QueueSnapshot(clips: [], overallProgress: 1, isRunning: false))
        XCTAssertNil(vm.remainingTimeText)
    }

    /// Ao ser liberado, o view model cancela a observação da fila (deinit).
    @MainActor
    func testViewModelCancelaObservacaoNoDeinit() throws {
        let h = try makeHarness(exporter: WritingClipExporter())
        var env: ViewModelEnvironment? = try ViewModelEnvironment(harness: h)
        weak var released = env?.viewModel
        guard let task = env?.viewModel.observeTask.current else {
            return XCTFail("Observação da fila não iniciada")
        }
        XCTAssertFalse(task.isCancelled, "Observação ativa enquanto o view model existe")
        env = nil
        XCTAssertNil(released, "O view model deveria ter sido liberado")
        XCTAssertTrue(task.isCancelled, "deinit deveria cancelar a observação da fila")
    }

    // MARK: Critério 36 — desfoque na escala da saída e contexto único

    func testCriterio36_fundoDesfocadoTemTamanhoDaSaidaReduzida() {
        let renderer = ReframerRenderer()
        let reframer = Reframer()
        var extents: [CGRect] = []
        for (w, h) in [(1920.0, 1080.0), (7680.0, 4320.0)] {
            let source = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            let geometry = reframer.geometry(for: CGSize(width: w, height: h), requested: .fundoDesfocado)
            let blurred = renderer.blurredBackground(source, geometry: geometry)
            extents.append(blurred.extent)
            XCTAssertEqual(blurred.extent, CGRect(x: 0, y: 0, width: 540, height: 960), "\(w)x\(h)")
        }
        XCTAssertEqual(extents[0], extents[1], "1080p e 8K desfocam no mesmo tamanho")
        XCTAssertEqual(renderer.backgroundWorkingSize, CGSize(width: 540, height: 960))
    }

    func testCriterio36_contextoCompartilhadoSemCache() {
        // Duas composições (fatos e modos diferentes, e exportadores distintos)
        // finalizam os quadros com o MESMO CIContext que makeComposition usa.
        let landscape = VideoTrackFacts(encodedSize: CGSize(width: 1920, height: 1080),
                                        preferredTransform: .identity, pixelAspect: .square, codec: nil,
                                        timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 3, timescale: 1)))
        let portrait = VideoTrackFacts(encodedSize: CGSize(width: 1080, height: 1920),
                                       preferredTransform: .identity, pixelAspect: .square, codec: nil,
                                       timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 3, timescale: 1)))
        let reframer = Reframer()
        let first = ClipExporter()
        let second = ClipExporter()
        let planA = first.compositionRenderPlan(
            facts: landscape, geometry: reframer.geometry(for: landscape.displaySize, requested: .corteCentral))
        let planB = second.compositionRenderPlan(
            facts: portrait, geometry: reframer.geometry(for: portrait.displaySize, requested: .fundoDesfocado))
        let planC = first.compositionRenderPlan(
            facts: portrait, geometry: reframer.geometry(for: portrait.displaySize, requested: .corteCentral))

        XCTAssertTrue(planA.contextBox === planB.contextBox, "Exportadores distintos: mesmo contexto")
        XCTAssertTrue(planA.contextBox === planC.contextBox, "Mesmo exportador, duas composições: mesmo contexto")
        XCTAssertTrue(planA.contextBox.context === planB.contextBox.context)
        XCTAssertTrue(planA.contextBox.context === planC.contextBox.context)
        XCTAssertTrue(planA.contextBox === CIContextBox.shared, "Padrão: contexto da sessão")
        XCTAssertFalse(planA.contextBox.cachesIntermediates)
        XCTAssertEqual(CIContextBox.makeOptions()[.cacheIntermediates] as? Bool, false)

        // O plano usa o contexto DO EXPORTADOR (injetado), não um global nem
        // um CIContext novo: com um box próprio, o === distingue os dois.
        let injected = CIContextBox(options: CIContextBox.makeOptions())
        XCTAssertFalse(injected === CIContextBox.shared, "pré-condição: box distinto do compartilhado")
        let custom = ClipExporter(profile: .reels,
                                  orientationPolicy: .current,
                                  toneMappingPolicy: .current,
                                  renderContext: injected)
        let planD = custom.compositionRenderPlan(
            facts: landscape, geometry: reframer.geometry(for: landscape.displaySize, requested: .corteCentral))
        XCTAssertTrue(planD.contextBox === injected, "O plano deve usar o contexto injetado no exportador")
        XCTAssertTrue(planD.contextBox.context === injected.context)
    }
}

/// Critério 32 (acesso durante toda a fila) pelo ExportViewModel, com um
/// vídeo sintético de 3 s. Separado de RobustnessTests para que o filtro
/// rápido (`PureLogicTests|RobustnessTests`) continue sem mídia.
final class ViewModelAccessTests: XCTestCase {
    private var harnesses: [QueueHarness] = []

    override func tearDown() {
        harnesses.forEach { $0.tearDown() }
        harnesses = []
    }

    /// Acesso security-scoped à origem e ao destino aberto uma vez antes da
    /// fila e fechado uma vez depois (pelo ExportViewModel).
    @MainActor
    func testCriterio32_acessoAbertoDuranteTodaAFila() async throws {
        let openAtExport = AccessSnapshots()
        let bookmarksBox = BookmarksBox()
        let exporter = ClosureClipExporter { segment, partial, progress in
            if let b = bookmarksBox.bookmarks, let source = bookmarksBox.source, let folder = bookmarksBox.folder {
                openAtExport.record(source: b.openCount(source), folder: b.openCount(folder))
            }
            try Data("clipe \(segment.index)".utf8).write(to: partial)
            progress(1)
        }
        let h = try QueueHarness(exporter: exporter)
        harnesses.append(h)
        let dir = try h.temp.subdirectory("fixtures")
        let source = try await FixtureGenerator.markers(width: 1920, height: 1080, frames: 90, in: dir, name: "acesso")
        let env = try ViewModelEnvironment(harness: h)
        bookmarksBox.bookmarks = env.bookmarks
        bookmarksBox.source = source
        bookmarksBox.folder = h.folder

        await env.viewModel.selecionarArquivo(source)
        XCTAssertTrue(env.viewModel.podeExportar)
        await env.viewModel.exportar()
        // Os snapshots chegam ao view model de forma assíncrona (AsyncStream).
        let vm = env.viewModel
        try await waitUntil { await MainActor.run { vm.algumPronto } }

        XCTAssertTrue(vm.algumPronto, "\(vm.clips.map(\.state))")
        XCTAssertEqual(openAtExport.values.first?.source, 1, "Origem aberta durante o clipe")
        XCTAssertEqual(openAtExport.values.first?.folder, 1, "Destino aberto durante o clipe")
        XCTAssertEqual(env.bookmarks.startCount(source), 1, "Origem aberta uma vez")
        XCTAssertEqual(env.bookmarks.openCount(source), 0, "Origem fechada ao fim")
        XCTAssertEqual(env.bookmarks.openCount(h.folder), 0, "Destino fechado ao fim")
        XCTAssertNil(env.viewModel.remainingTimeText, "Sem estimativa depois do fim")
    }

    @MainActor
    func testQuantidadeDeReelsInvalidaMostraDuracaoExcedida() async throws {
        let h = try QueueHarness(exporter: WritingClipExporter())
        harnesses.append(h)
        let dir = try h.temp.subdirectory("duration-check")
        let source = try await FixtureGenerator.markers(
            width: 1920, height: 1080, frames: 180, in: dir, name: "six-seconds")
        let env = try ViewModelEnvironment(harness: h)
        env.viewModel.clipDuration = 3
        env.viewModel.reelCount = 3
        await env.viewModel.selecionarArquivo(source)

        XCTAssertEqual(env.viewModel.maximumAvailableReelCount, 2)
        XCTAssertTrue(env.viewModel.reelDurationError?.contains("9 s") == true)
        XCTAssertTrue(env.viewModel.reelDurationError?.contains("6 s") == true)
        XCTAssertFalse(env.viewModel.podeExportar)

        env.viewModel.reelCount = 2
        XCTAssertNil(env.viewModel.reelDurationError)
        XCTAssertEqual(env.viewModel.segments.count, 2)
        XCTAssertTrue(env.viewModel.podeExportar)
    }

    @MainActor
    func testSelecaoManualDeTrechosExportaSemAnaliseDeFala() async throws {
        let h = try QueueHarness(exporter: WritingClipExporter())
        harnesses.append(h)
        let dir = try h.temp.subdirectory("manual-selection")
        let source = try await FixtureGenerator.markers(
            width: 1920, height: 1080, frames: 300, in: dir, name: "manual")
        let speech = StubSpeechTranscriber(words: [])
        let env = try ViewModelEnvironment(harness: h, speechTranscriber: speech)
        env.viewModel.clipDuration = 3
        env.viewModel.reelCount = 1
        await env.viewModel.selecionarArquivo(source)

        env.viewModel.escolherTrechosManualmente()
        XCTAssertTrue(env.viewModel.segments.isEmpty)
        XCTAssertFalse(env.viewModel.podeExportar)
        env.viewModel.setManualSelectionRange(start: 1.2, end: 4.2)
        env.viewModel.addManualSegment()
        env.viewModel.setManualSelectionRange(start: 5.2, end: 8.2)
        env.viewModel.addManualSegment()

        XCTAssertEqual(env.viewModel.segments, [
            ClipSegment(index: 0, frameStart: 36, frameCount: 90),
            ClipSegment(index: 1, frameStart: 156, frameCount: 90)
        ])
        XCTAssertTrue(env.viewModel.podeExportar)
        XCTAssertEqual(speech.callCount, 0)

        await env.viewModel.exportar()
        try await waitUntil {
            await MainActor.run {
                env.viewModel.clips.count == 2 && env.viewModel.algumPronto
            }
        }
        XCTAssertEqual(env.viewModel.clips.map(\.segment.frameStart), [36, 156])
        XCTAssertEqual(speech.callCount, 0)
    }

    @MainActor
    func testExportIgnoraPreferenciaAntigaDeLegendas() async throws {
        let capture = CaptionRequestCapture()
        let exporter = ClosureClipExporter({ _, partial, progress in
            try Data("clipe sem legenda".utf8).write(to: partial)
            progress(1)
        }, onRequest: { settings, cues in
            capture.record(settings: settings, cues: cues)
        })
        let h = try QueueHarness(exporter: exporter)
        harnesses.append(h)
        h.preferences.defaultCaptionSettings = CaptionSettings(isEnabled: true)
        let speech = StubSpeechTranscriber(words: [])
        let env = try ViewModelEnvironment(harness: h, speechTranscriber: speech)
        let dir = try h.temp.subdirectory("caption-check")
        let source = try await FixtureGenerator.markers(
            width: 1920, height: 1080, frames: 90, in: dir, name: "captions")
        env.viewModel.clipDuration = 3
        env.viewModel.reelCount = 1

        await env.viewModel.selecionarArquivo(source)
        await env.viewModel.exportar()
        try await waitUntil { await MainActor.run { env.viewModel.algumPronto } }

        XCTAssertEqual(speech.callCount, 0)
        XCTAssertEqual(capture.result.0?.isEnabled, false)
        XCTAssertEqual(capture.result.1 ?? [], [])
    }
}

// MARK: - Caixas auxiliares (Sendable) dos testes acima

final class ErrorBox: @unchecked Sendable {
    let error: Error
    init(_ error: Error) { self.error = error }
}

final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _url: URL?
    var url: URL? {
        get { lock.lock(); defer { lock.unlock() }; return _url }
        set { lock.lock(); _url = newValue; lock.unlock() }
    }
}

final class ClockBox: @unchecked Sendable {
    var now: TimeInterval = 0
}

final class BookmarksBox: @unchecked Sendable {
    var bookmarks: CountingBookmarkCoding?
    var source: URL?
    var folder: URL?
}

final class AccessSnapshots: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [(source: Int, folder: Int)] = []
    func record(source: Int, folder: Int) { lock.lock(); _values.append((source, folder)); lock.unlock() }
    var values: [(source: Int, folder: Int)] { lock.lock(); defer { lock.unlock() }; return _values }
}
