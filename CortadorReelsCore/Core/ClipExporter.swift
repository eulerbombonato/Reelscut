import Foundation
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo

// Código escrito SEM compilador (Windows). Cada ponto de incerteza de API está
// marcado com "INCERTEZA" para revisão na primeira compilação no Mac.

public enum ClipExportError: Error, LocalizedError, Equatable {
    case semFaixaDeVideo
    case leituraFalhou
    case gravacaoFalhou
    case composicaoFalhou
    case audioFalhou(Int32)
    /// N1: quadros ou amostras de áudio gravados diferentes do trecho.
    case clipeIncompleto(esperado: Int, gravado: Int)

    public var errorDescription: String? {
        switch self {
        case .semFaixaDeVideo: return "O vídeo de origem não tem faixa de vídeo legível."
        case .leituraFalhou: return "Falha ao ler o vídeo de origem."
        case .gravacaoFalhou: return "Falha ao gravar o clipe."
        case .composicaoFalhou: return "Falha ao preparar o reenquadramento."
        case let .audioFalhou(code): return "Falha ao processar o áudio (código \(code))."
        case let .clipeIncompleto(esperado, gravado):
            return "O clipe ficou incompleto (\(gravado) de \(esperado) quadros) e foi descartado."
        }
    }
}

// MARK: - Chaves AVFoundation derivadas do ExportProfile

extension ExportProfile {
    var frameDuration: CMTime { CMTime(value: 1, timescale: CMTimeScale(framesPerSecond)) }

    var renderSize: CGSize { CGSize(width: outputWidth, height: outputHeight) }

    var avProfileLevel: String {
        switch videoCodec {
        case .h264HighAutoLevel: return AVVideoProfileLevelH264HighAutoLevel
        }
    }

    var avColorPrimaries: String {
        switch colorStandard { case .itur709: return AVVideoColorPrimaries_ITU_R_709_2 }
    }

    var avTransferFunction: String {
        switch colorStandard { case .itur709: return AVVideoTransferFunction_ITU_R_709_2 }
    }

    var avYCbCrMatrix: String {
        switch colorStandard { case .itur709: return AVVideoYCbCrMatrix_ITU_R_709_2 }
    }

    var videoWriterSettings: [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outputWidth,
            AVVideoHeightKey: outputHeight,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: avColorPrimaries,
                AVVideoTransferFunctionKey: avTransferFunction,
                AVVideoYCbCrMatrixKey: avYCbCrMatrix
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: averageVideoBitRate,
                AVVideoMaxKeyFrameIntervalKey: maxKeyFrameInterval,
                AVVideoProfileLevelKey: avProfileLevel,
                AVVideoExpectedSourceFrameRateKey: framesPerSecond
            ] as [String: Any]
        ]
    }

    /// Leitura em 8 bits 4:2:0 video range.
    var readerPixelSettings: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
    }
}

// MARK: - Exportador real

/// Implementação de ClipExporting (5.1, 5.2). Escreve SOMENTE em `partialURL`.
public struct ClipExporter: ClipExporting {
    public let profile: ExportProfile
    public let orientationPolicy: OrientationPolicy
    public let toneMappingPolicy: ToneMappingPolicy
    /// Contexto Core Image usado por TODAS as composições deste exportador
    /// (6.7, critério 36). Exposto (internal) para que o teste verifique que
    /// composições distintas usam o mesmo contexto.
    let renderContext: CIContextBox

    public init(profile: ExportProfile = .reels,
                orientationPolicy: OrientationPolicy = .current,
                toneMappingPolicy: ToneMappingPolicy = .current) {
        self.init(profile: profile,
                  orientationPolicy: orientationPolicy,
                  toneMappingPolicy: toneMappingPolicy,
                  renderContext: .shared)
    }

    /// Injeção do contexto (internal: CIContextBox não é público).
    init(profile: ExportProfile,
         orientationPolicy: OrientationPolicy,
         toneMappingPolicy: ToneMappingPolicy,
         renderContext: CIContextBox) {
        self.profile = profile
        self.orientationPolicy = orientationPolicy
        self.toneMappingPolicy = toneMappingPolicy
        self.renderContext = renderContext
    }

    public func export(source: URL,
                       segment: ClipSegment,
                       mode: ReframeMode,
                       webcamCutout: WebcamCutout,
                       captionSettings: CaptionSettings,
                       captionCues: [CaptionCue],
                       to partialURL: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ClipExportError.semFaixaDeVideo
        }
        let facts = try await VideoTrackFacts.load(from: videoTrack)
        let geometry = Reframer(profile: profile).geometry(for: facts.displaySize,
                                                            requested: mode,
                                                            webcamCutout: webcamCutout)

        // Janela do clipe: instante 0 = timeRange.start da faixa de vídeo.
        let fps = CMTimeScale(profile.framesPerSecond)
        let windowStart = CMTimeAdd(facts.timeRange.start,
                                    CMTime(value: CMTimeValue(segment.frameStart), timescale: fps))
        let windowDuration = CMTime(value: CMTimeValue(segment.frameCount), timescale: fps)
        let window = CMTimeRange(start: windowStart, duration: windowDuration)

        let composition = try await makeComposition(asset: asset, facts: facts, geometry: geometry,
                                                    captionSettings: captionSettings,
                                                    captionCues: captionCues)

        // Leitura
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = window
        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: [videoTrack],
                                                              videoSettings: profile.readerPixelSettings)
        videoOutput.videoComposition = composition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw ClipExportError.leituraFalhou }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderAudioMixOutput?
        if let audioTrack = try await AudioPipeline.firstEnabledAudioTrack(of: asset) {
            let output = AVAssetReaderAudioMixOutput(audioTracks: [audioTrack],
                                                     audioSettings: AudioPipeline.readerSettings(profile: profile))
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw ClipExportError.leituraFalhou }
            reader.add(output)
            audioOutput = output
        }

        // Gravação
        let writer = try AVAssetWriter(outputURL: partialURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = profile.optimizeForNetworkUse
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: profile.videoWriterSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
                                                           sourcePixelBufferAttributes: nil)
        let audioInput = AVAssetWriterInput(mediaType: .audio,
                                            outputSettings: AudioPipeline.writerSettings(profile: profile))
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw ClipExportError.gravacaoFalhou }
        writer.add(videoInput)
        writer.add(audioInput)

        let audioFeeder = try AudioClipFeeder(output: audioOutput,
                                              windowStart: windowStart,
                                              totalSamples: segment.frameCount * profile.audioSamplesPerFrame,
                                              profile: profile)
        let videoFeeder = VideoFrameFeeder(source: videoOutput,
                                           sink: adaptor,
                                           writerError: { writer.error },
                                           frameCount: segment.frameCount,
                                           windowStart: windowStart,
                                           timescale: fps,
                                           progress: progress)
        let control = WriteControl(reader: reader, writer: writer)

        try await withTaskCancellationHandler {
            if control.isCancelled || Task.isCancelled { throw CancellationError() }
            guard reader.startReading() else { throw reader.error ?? ClipExportError.leituraFalhou }
            // A partir daqui cancelReading é permitido (N1).
            control.markReadingStarted()
            guard writer.startWriting() else {
                control.abortWriting()
                // writer.error pode ser disco cheio: a ExportQueue classifica (6.7).
                throw writer.error ?? ClipExportError.gravacaoFalhou
            }
            writer.startSession(atSourceTime: .zero)
            control.markWritingStarted()

            do {
                async let videoDone: Void = pump(videoInput, label: "cortadorreels.video", control: control) {
                    try videoFeeder.appendNext()
                }
                async let audioDone: Void = pump(audioInput, label: "cortadorreels.audio", control: control) {
                    guard let buffer = try audioFeeder.nextBuffer() else { return false }
                    guard audioInput.append(buffer) else { throw writer.error ?? ClipExportError.gravacaoFalhou }
                    return true
                }
                _ = try await (videoDone, audioDone)
            } catch {
                control.abortWriting()
                if control.isCancelled { throw CancellationError() }
                throw control.firstFailure ?? error
            }

            // A partir daqui o cancelamento externo não chama mais
            // cancelWriting (não concorre com finishWriting); o fluxo decide.
            guard control.beginFinishing(), !Task.isCancelled else {
                control.abortWriting()
                if control.isCancelled || Task.isCancelled { throw CancellationError() }
                throw control.firstFailure ?? ClipExportError.gravacaoFalhou
            }
            if reader.status == .failed {
                control.abortWriting()
                throw reader.error ?? ClipExportError.leituraFalhou
            }

            // N1: exatamente frameCount quadros e todo o áudio; senão o
            // clipe falha e o parcial não é promovido (a ExportQueue o apaga).
            do {
                try ClipCompletion.verify(expectedFrames: segment.frameCount,
                                          writtenFrames: videoFeeder.written,
                                          audioComplete: audioFeeder.isFinished)
            } catch {
                control.abortWriting()
                throw error
            }
            // Limite atingido: encerra a leitura (cancelReading só depois de
            // startReading; não concorre com as bombas, que já terminaram).
            control.finishReading()

            // Duração exata do clipe: fim do último quadro gravado.
            writer.endSession(atSourceTime: videoFeeder.endTime)
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw writer.error ?? ClipExportError.gravacaoFalhou
            }
            progress(1)
        } onCancel: {
            // Interrompe leitura e gravação (cancelWriting) e retoma as
            // continuações das duas bombas com CancellationError, para que o
            // async let nunca fique pendurado.
            control.cancel()
        }
    }

    // MARK: Composição (5.1)

    private func makeComposition(asset: AVAsset,
                                 facts: VideoTrackFacts,
                                 geometry: ReframeGeometry,
                                 captionSettings: CaptionSettings,
                                 captionCues: [CaptionCue]) async throws -> AVMutableVideoComposition {
        let plan = compositionRenderPlan(facts: facts, geometry: geometry,
                                         captionSettings: captionSettings,
                                         captionCues: captionCues)

        // INCERTEZA: variante assíncrona (macOS 13+) de
        // videoComposition(with:applyingCIFiltersWithHandler:). O handler é
        // chamado fora da main thread; tudo o que ele captura é imutável.
        let composition = try await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                do {
                    let output = try plan.render(request.sourceImage, at: request.compositionTime)
                    request.finish(with: output, context: plan.contextBox.context)
                } catch {
                    request.finish(with: error)
                }
            })

        composition.renderSize = profile.renderSize
        composition.frameDuration = profile.frameDuration
        // sourceTrackIDForFrameTiming fica no padrão (kCMPersistentTrackID_Invalid):
        // um quadro a cada frameDuration → 30 fps constantes.
        composition.colorPrimaries = profile.avColorPrimaries
        composition.colorTransferFunction = profile.avTransferFunction
        composition.colorYCbCrMatrix = profile.avYCbCrMatrix
        return composition
    }

    /// Tudo o que o handler de uma composição captura, inclusive o contexto
    /// Core Image com que cada quadro é finalizado. Internal para o critério 36.
    func compositionRenderPlan(facts: VideoTrackFacts,
                               geometry: ReframeGeometry,
                               captionSettings: CaptionSettings = .default,
                               captionCues: [CaptionCue] = []) -> CompositionRenderPlan {
        CompositionRenderPlan(
            renderer: ReframerRenderer(profile: profile),
            orientation: orientationPolicy.coreImageTransform(for: facts.preferredTransform),
            pixelAspectScale: Reframer.pixelAspectScaleInDisplay(pixelAspect: facts.pixelAspect,
                                                                 preferredTransform: facts.preferredTransform),
            toneMapping: toneMappingPolicy,
            geometry: geometry,
            captionSettings: captionSettings,
            captionCues: captionCues,
            assetStartTime: facts.timeRange.start,
            // Contexto ÚNICO da sessão, sem cache de intermediários (6.7).
            contextBox: renderContext)
    }
}

/// Parâmetros imutáveis do handler de composição (capturados fora da main thread).
struct CompositionRenderPlan: Sendable {
    let renderer: ReframerRenderer
    let orientation: CGAffineTransform?
    let pixelAspectScale: (x: CGFloat, y: CGFloat)
    let toneMapping: ToneMappingPolicy
    let geometry: ReframeGeometry
    let captionSettings: CaptionSettings
    let captionCues: [CaptionCue]
    let assetStartTime: CMTime
    let contextBox: CIContextBox

    func render(_ source: CIImage, at compositionTime: CMTime) throws -> CIImage {
        let prepared = renderer.prepareSource(source, orientation: orientation, pixelAspectScale: pixelAspectScale)
        let output = try renderer.render(toneMapping.apply(prepared), geometry: geometry)
        guard captionSettings.isEnabled,
              let cue = activeCaption(at: compositionTime) else { return output }

        let outputSize = renderer.profile.renderSize
        let centerX = min(max(captionSettings.centerX, 0.1), 0.9)
        let maxWidth = CaptionOverlayRenderer.maximumWidth(
            outputWidth: outputSize.width, centerX: centerX)
        let caption = try CaptionOverlayRenderer.image(text: cue.text,
                                                       font: captionSettings.font,
                                                       fontSize: captionSettings.fontSize,
                                                       maxWidth: maxWidth)
        let verticalMargin = min(0.5, (caption.extent.height / 2 + 8) / outputSize.height)
        let centerY = min(max(captionSettings.centerY, Double(verticalMargin)),
                          1 - Double(verticalMargin))
        let positioned = caption.transformed(by: CGAffineTransform(
            translationX: CGFloat(centerX) * outputSize.width - caption.extent.width / 2,
            y: outputSize.height - CGFloat(centerY) * outputSize.height - caption.extent.height / 2))
        return positioned.composited(over: output)
            .cropped(to: CGRect(origin: .zero, size: outputSize))
    }

    private func activeCaption(at compositionTime: CMTime) -> CaptionCue? {
        let elapsed = CMTimeGetSeconds(CMTimeSubtract(compositionTime, assetStartTime))
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        let frame = Int((elapsed * Double(renderer.profile.framesPerSecond)).rounded())
        return captionCues.first { frame >= $0.startFrame && frame < $0.endFrame }
    }
}

// MARK: - Auxiliares de gravação

/// CIContext com espaço de trabalho LINEAR (extendedLinearSRGB, primárias
/// BT.709) e formato de meia precisão, para escala e desfoque em luz linear.
///
/// 6.7: um único contexto compartilhado por todas as exportações da sessão
/// (criar um por clipe recria caches e pipelines Metal), com
/// `cacheIntermediates = false`, para que o cache de intermediários não cresça
/// com a duração do vídeo.
final class CIContextBox: @unchecked Sendable {
    // @unchecked: CIContext é thread-safe (documentado pela Apple); as opções
    // são imutáveis depois da criação.
    let context: CIContext
    private let cacheIntermediatesOption: Bool

    /// Internal (não private) para que os testes injetem um contexto próprio
    /// e provem que o plano usa o contexto do exportador, não um global.
    init(options: [CIContextOption: Any]) {
        self.cacheIntermediatesOption = (options[.cacheIntermediates] as? Bool) ?? true
        self.context = CIContext(options: options)
    }

    static let shared = CIContextBox(options: makeOptions())

    static func makeOptions() -> [CIContextOption: Any] {
        var options: [CIContextOption: Any] = [
            .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
            .cacheIntermediates: false
        ]
        if let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) {
            options[.workingColorSpace] = linear
        }
        return options
    }

    /// `cacheIntermediates` com que o contexto foi criado (critério 36).
    var cachesIntermediates: Bool { cacheIntermediatesOption }
}

/// Alvo mínimo que o WriteControl precisa interromper (permite testar o
/// destravamento das bombas sem AVFoundation real).
protocol WriteStopping: AnyObject {
    func stopReading()
    func stopWriting()
}

/// Liga leitor e gravador reais ao WriteControl.
final class AVWriteStopper: WriteStopping, @unchecked Sendable {
    // @unchecked: AVAssetReader/AVAssetWriter só recebem cancel*, chamados
    // no máximo uma vez cada (garantido pelo WriteControl).
    private let reader: AVAssetReader
    private let writer: AVAssetWriter

    init(reader: AVAssetReader, writer: AVAssetWriter) {
        self.reader = reader
        self.writer = writer
    }

    func stopReading() { reader.cancelReading() }
    // INCERTEZA: cancelWriting "bloqueia até terminarem os appends em
    // andamento" (documentação). Não é chamado de dentro do bloco de
    // requestMediaDataWhenReady (ver `pump`), para não arriscar espera circular.
    func stopWriting() { writer.cancelWriting() }
}

/// Coordena parada entre o handler de cancelamento, as duas bombas e o fluxo
/// principal (M4):
/// - as continuações (ResumeOnce) das duas bombas ficam registradas aqui;
/// - no cancelamento ou no PRIMEIRO erro: cancela a leitura, chama
///   `cancelWriting` (uma única vez, e só enquanto a gravação está em
///   andamento e antes de `finishWriting`) e retoma as duas continuações com
///   falha — nenhuma bomba fica esperando um `requestMediaDataWhenReady` que
///   não virá;
/// - uma bomba que se registre depois da parada é retomada na hora.
final class WriteControl: @unchecked Sendable {
    // @unchecked: todo estado mutável protegido por `lock`.
    private let lock = NSLock()
    private var cancelled = false
    private var failure: Error?
    private var readingStarted = false
    private var writingStarted = false
    private var finishing = false
    private var readingStopped = false
    private var writingStopped = false
    private var pending: [ResumeOnce] = []
    private let target: WriteStopping

    init(target: WriteStopping) {
        self.target = target
    }

    convenience init(reader: AVAssetReader, writer: AVAssetWriter) {
        self.init(target: AVWriteStopper(reader: reader, writer: writer))
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Cancelado ou com erro: as bombas devem parar.
    var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled || failure != nil
    }

    /// Primeiro erro registrado por uma bomba (nil se não houve).
    var firstFailure: Error? {
        lock.lock(); defer { lock.unlock() }
        return failure
    }

    /// Continuações registradas e ainda não retomadas pela parada (testes).
    var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count
    }

    /// Chamado logo depois de `startReading` ter sucesso. Antes disso,
    /// nenhuma parada chama `cancelReading` (N1).
    func markReadingStarted() {
        lock.lock(); readingStarted = true; lock.unlock()
    }

    /// Chamado logo depois de `startWriting` ter sucesso. No fluxo real,
    /// `startReading` sempre vem antes; por isso também marca a leitura.
    func markWritingStarted() {
        lock.lock(); readingStarted = true; writingStarted = true; lock.unlock()
    }

    /// Fim normal: as duas bombas terminaram e o clipe está completo. Encerra
    /// a leitura uma única vez (se tiver começado), sem tocar na gravação.
    func finishReading() {
        lock.lock()
        let stopRead = readingStarted && !readingStopped
        if stopRead { readingStopped = true }
        lock.unlock()
        if stopRead { target.stopReading() }
    }

    /// Registra a continuação de uma bomba. Se já houve parada, retoma na hora.
    func register(_ once: ResumeOnce) {
        lock.lock()
        let stopError: Error? = cancelled ? CancellationError() : failure
        if stopError == nil { pending.append(once) }
        lock.unlock()
        if let stopError { once.resume(with: .failure(stopError)) }
    }

    /// Cancelamento externo (Task cancelada).
    func cancel() {
        stop(error: CancellationError(), isCancel: true)
    }

    /// Primeiro erro de uma bomba: derruba a gravação e destrava a outra bomba.
    func fail(_ error: Error) {
        stop(error: error, isCancel: false)
    }

    /// As duas bombas terminaram: a partir daqui só o fluxo principal mexe no
    /// writer (finishWriting). Retorna false se houve parada antes.
    func beginFinishing() -> Bool {
        lock.lock(); defer { lock.unlock() }
        finishing = true
        return !cancelled && failure == nil
    }

    /// Chamado pelo fluxo principal (sequencial em relação a finishWriting).
    func abortWriting() {
        lock.lock()
        let stopRead = readingStarted && !readingStopped
        if stopRead { readingStopped = true }
        let stopWrite = writingStarted && !writingStopped
        writingStopped = writingStopped || writingStarted
        lock.unlock()
        if stopRead { target.stopReading() }
        if stopWrite { target.stopWriting() }
    }

    private func stop(error: Error, isCancel: Bool) {
        lock.lock()
        if isCancel {
            cancelled = true
        } else if failure == nil, !cancelled {
            failure = error
        }
        let resumeError: Error = cancelled ? CancellationError() : (failure ?? error)
        let toResume = pending
        pending = []
        // cancelReading só depois de startReading (N1).
        let stopRead = readingStarted && !readingStopped
        if stopRead { readingStopped = true }
        // Não concorre com finishWriting: depois de beginFinishing, quem
        // decide é o fluxo principal.
        let stopWrite = writingStarted && !finishing && !writingStopped
        if stopWrite { writingStopped = true }
        lock.unlock()

        // Faz copyNextSampleBuffer retornar nil.
        if stopRead { target.stopReading() }
        if stopWrite { target.stopWriting() }
        for once in toResume { once.resume(with: .failure(resumeError)) }
    }
}

/// Origem de quadros do alimentador (a saída de composição do leitor; nos
/// testes, uma fonte falsa — critério 33).
protocol VideoSampleSource: AnyObject {
    func copyNextSampleBuffer() -> CMSampleBuffer?
}

/// Destino dos pixel buffers (o adaptor do writer; nos testes, um dublê).
protocol PixelBufferSink: AnyObject {
    func append(_ pixelBuffer: CVPixelBuffer, withPresentationTime presentationTime: CMTime) -> Bool
}

// INCERTEZA: conformidade retroativa de classes Objective-C a protocolos
// Swift usando os métodos existentes (assinaturas conferidas na documentação,
// sem compilador).
extension AVAssetReaderOutput: VideoSampleSource {}
extension AVAssetWriterInputPixelBufferAdaptor: PixelBufferSink {}

/// Grava os quadros do vídeo (exatamente `frameCount` quadros no máximo) com
/// o PTS ENTREGUE PELA COMPOSIÇÃO menos o início da janela. Assim, os
/// intervalos gravados são os da composição (1/30 s se `frameDuration`
/// estiver correto) e a medição de intervalos nos testes tem sentido: uma
/// composição sem `frameDuration` apareceria com intervalos da origem.
///
/// Memória constante (6.7): cada quadro é processado dentro de um
/// `autoreleasepool` e nenhum buffer é guardado entre chamadas.
final class VideoFrameFeeder: @unchecked Sendable {
    // @unchecked: acessado só pela fila serial do input de vídeo (e lido
    // pelo fluxo principal só depois de as bombas terminarem).
    private let source: VideoSampleSource
    private let sink: PixelBufferSink
    private let writerError: () -> Error?
    private let frameCount: Int
    private let windowStart: CMTime
    private let frameDuration: CMTime
    private let progress: @Sendable (Double) -> Void
    private var origin: CMTime?
    private var lastTime: CMTime?
    private(set) var written = 0

    private enum Step { case appended, skipped, exhausted }

    init(source: VideoSampleSource,
         sink: PixelBufferSink,
         writerError: @escaping () -> Error?,
         frameCount: Int,
         windowStart: CMTime,
         timescale: CMTimeScale,
         progress: @escaping @Sendable (Double) -> Void) {
        self.source = source
        self.sink = sink
        self.writerError = writerError
        self.frameCount = frameCount
        self.windowStart = windowStart
        self.frameDuration = CMTime(value: 1, timescale: timescale)
        self.progress = progress
    }

    /// Fim do último quadro gravado (para endSession).
    var endTime: CMTime {
        guard let lastTime else { return .zero }
        return CMTimeAdd(lastTime, frameDuration)
    }

    /// `true` quando os `frameCount` quadros foram gravados.
    var reachedLimit: Bool { written >= frameCount }

    /// Retorna false quando terminou (limite atingido ou origem esgotada).
    /// Ao atingir o limite, NÃO pede mais quadros à origem.
    func appendNext() throws -> Bool {
        while written < frameCount {
            let step = try autoreleasepool { try appendOne() }
            switch step {
            case .appended: return true
            case .skipped: continue
            case .exhausted: return false
            }
        }
        return false
    }

    private func appendOne() throws -> Step {
        guard let sample = source.copyNextSampleBuffer() else { return .exhausted }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
            throw ClipExportError.leituraFalhou
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isNumeric else { throw ClipExportError.composicaoFalhou }

        if origin == nil {
            let offset = CMTimeSubtract(pts, windowStart)
            // Quadro antes da janela (arredondamento do timeRange do
            // reader): descartado, não conta em frameCount.
            if CMTimeCompare(offset, .zero) < 0 { return .skipped }
            // INCERTEZA: alinhamento da grade da composição quando o
            // início da janela não é múltiplo de 1/30 s do instante 0 da
            // composição (ex.: timeRange.start = 1001/30000). Deslocamento
            // menor que um quadro é absorvido para o clipe começar em 0
            // (sem edit vazio); os intervalos não mudam.
            origin = CMTimeCompare(offset, frameDuration) < 0 ? pts : windowStart
        }
        guard let origin else { throw ClipExportError.composicaoFalhou }
        let time = CMTimeSubtract(pts, origin)
        // Carimbos devem crescer estritamente; repetição = composição errada.
        if let lastTime, CMTimeCompare(time, lastTime) <= 0 {
            throw ClipExportError.composicaoFalhou
        }
        guard sink.append(pixelBuffer, withPresentationTime: time) else {
            throw writerError() ?? ClipExportError.gravacaoFalhou
        }
        lastTime = time
        written += 1
        if written % 15 == 0 || written == frameCount {
            progress(Double(written) / Double(max(frameCount, 1)))
        }
        return .appended
    }
}

/// Garante uma única retomada da continuação.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    var isDone: Bool {
        lock.lock(); defer { lock.unlock() }
        return continuation == nil
    }

    func resume(with result: Result<Void, Error>) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }
}

/// Alimenta um input com `requestMediaDataWhenReady` (o writer intercala as
/// faixas) até `produce` retornar false, lançar erro ou haver parada.
/// A continuação fica registrada no WriteControl: se a OUTRA bomba falhar ou
/// a Task for cancelada, ela é retomada mesmo que o bloco nunca mais seja
/// chamado (ex.: writer falhou e isReadyForMoreMediaData não volta a true).
private func pump(_ input: AVAssetWriterInput,
                  label: String,
                  control: WriteControl,
                  produce: @escaping () throws -> Bool) async throws {
    let queue = DispatchQueue(label: label)
    let box = UncheckedBox(input: input, produce: produce)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        let once = ResumeOnce(continuation)
        control.register(once)
        if once.isDone { return } // já havia parada: retomada no register
        box.input.requestMediaDataWhenReady(on: queue) {
            while box.input.isReadyForMoreMediaData {
                // Retomada pelo WriteControl (parada): o writer será/foi
                // cancelado; não chamamos markAsFinished.
                if once.isDone { return }
                if control.isStopped {
                    once.resume(with: .failure(CancellationError()))
                    return
                }
                do {
                    // Memória constante (6.7): um pool por iteração do laço de cópia.
                    let more = try autoreleasepool { try box.produce() }
                    if !more {
                        box.input.markAsFinished()
                        once.resume(with: .success(()))
                        return
                    }
                } catch {
                    once.resume(with: .failure(error))
                    // Fora da fila do input: cancelWriting não é chamado de
                    // dentro do bloco de requestMediaDataWhenReady.
                    DispatchQueue.global(qos: .userInitiated).async { control.fail(error) }
                    return
                }
            }
        }
    }
}

/// Embrulho para levar o input e o produtor para o bloco da fila.
private final class UncheckedBox: @unchecked Sendable {
    let input: AVAssetWriterInput
    let produce: () throws -> Bool

    init(input: AVAssetWriterInput, produce: @escaping () throws -> Bool) {
        self.input = input
        self.produce = produce
    }
}
