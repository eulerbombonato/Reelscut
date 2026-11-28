import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

// Geradores de vídeos SINTÉTICOS (10.1). Todo conteúdo é gerado em memória e
// gravado em diretório temporário; nenhum vídeo real é usado.

enum FixtureError: Error { case writerFailed(String), poolUnavailable, preconditionFailed(String) }

// MARK: - Marcadores

/// Cores dos marcadores (RGB 8 bits), distintas e com luma ≥ 180.
enum MarkerColor: CaseIterable {
    case top, bottom, left, right, center

    var rgb: (r: UInt8, g: UInt8, b: UInt8) {
        switch self {
        case .top: return (255, 255, 0)      // amarelo
        case .bottom: return (0, 255, 255)   // ciano
        case .left: return (255, 170, 255)   // rosa
        case .right: return (150, 255, 150)  // verde claro
        case .center: return (255, 255, 255) // branco
        }
    }

    /// Cb/Cr esperados (BT.709, video range 8 bits), para classificar a cor.
    var expectedChroma709: (cb: Double, cr: Double) {
        let r = Double(rgb.r) / 255, g = Double(rgb.g) / 255, b = Double(rgb.b) / 255
        let yy = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (128 + 224 * (b - yy) / 1.8556, 128 + 224 * (r - yy) / 1.5748)
    }
}

/// Layout do padrão de marcadores numa imagem de exibição W × H (origem no topo).
struct MarkerLayout {
    static let markerSide = 64.0
    static let cellSide = 40.0
    static let cellCount = 14
    static let counterGap = 16.0

    let width: Double
    let height: Double

    func rect(_ marker: MarkerColor) -> CGRect {
        let s = Self.markerSide
        switch marker {
        case .top: return CGRect(x: (width - s) / 2, y: 0, width: s, height: s)
        case .bottom: return CGRect(x: (width - s) / 2, y: height - s, width: s, height: s)
        case .left: return CGRect(x: 0, y: (height - s) / 2, width: s, height: s)
        case .right: return CGRect(x: width - s, y: (height - s) / 2, width: s, height: s)
        case .center: return CGRect(x: (width - s) / 2, y: (height - s) / 2, width: s, height: s)
        }
    }

    /// Contador: centralizado na horizontal, 16 px abaixo do marcador central.
    /// No 1920 × 1080: x 680–1240, y 588–628.
    var counterOrigin: CGPoint {
        CGPoint(x: (width - Self.cellSide * Double(Self.cellCount)) / 2,
                y: rect(.center).maxY + Self.counterGap)
    }

    func cellRect(_ i: Int) -> CGRect {
        CGRect(x: Double(counterOrigin.x) + Self.cellSide * Double(i), y: Double(counterOrigin.y),
               width: Self.cellSide, height: Self.cellSide)
    }

    func cellCenters() -> [CGPoint] {
        (0..<Self.cellCount).map { CGPoint(x: cellRect($0).midX, y: cellRect($0).midY) }
    }
}

// MARK: - Rotação

enum FixtureRotation: CaseIterable {
    case none, r90, r180, r270, mirrored

    func encodedSize(display: CGSize) -> CGSize {
        switch self {
        case .r90, .r270: return CGSize(width: display.height, height: display.width)
        default: return display
        }
    }

    /// `preferredTransform` (codificado → exibição, origem no topo).
    func transform(encoded e: CGSize) -> CGAffineTransform {
        switch self {
        case .none: return .identity
        case .r90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: e.height, ty: 0)
        case .r180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: e.width, ty: e.height)
        case .r270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: e.width)
        case .mirrored: return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: e.width, ty: 0)
        }
    }
}

// MARK: - Especificação

struct VideoFixtureSpec {
    enum Content { case markers(counter: Bool), noise, flatGray }
    enum Timing { case constant(fps: Int32), variable }

    /// Dimensão de EXIBIÇÃO.
    var width = 1920
    var height = 1080
    var frameCount = 90
    var timing: Timing = .constant(fps: 30)
    var codec: AVVideoCodecType = .h264
    /// Em quadros. GOP longo = 300 (10 s a 30 fps).
    var keyFrameInterval = 30
    var bitRate = 2_000_000
    var content: Content = .markers(counter: true)
    var rotation: FixtureRotation = .none
    /// Primeira amostra depois do startSession(.zero) → edit vazio (critério 9).
    var firstSampleOffset: CMTime = .zero
    var fileType: AVFileType = .mov
    var audio: AudioFixtureSpec?
    /// PAR não quadrado (fatia 1.1, critério 27): `width` × `height` continua
    /// sendo a dimensão de EXIBIÇÃO; o quadro codificado fica com largura
    /// width × v / h (ex.: 1920 de exibição com 4:3 → 1440 codificados).
    /// Só sem rotação.
    var pixelAspect: (h: Int, v: Int)?

    /// Dimensão do quadro CODIFICADO (rotação ou PAR).
    var encodedSize: CGSize {
        if let par = pixelAspect {
            let w = (Double(width) * Double(par.v) / Double(par.h)).rounded()
            return CGSize(width: w, height: Double(height))
        }
        return rotation.encodedSize(display: CGSize(width: width, height: height))
    }

    func frameTimes() -> [CMTime] {
        switch timing {
        case .constant(let fps):
            return (0..<frameCount).map {
                CMTimeAdd(firstSampleOffset, CMTime(value: CMTimeValue($0), timescale: fps))
            }
        case .variable:
            // Durações alternadas 1/24, 1/40 e 1/30 s (timescale 600): média ≈ 30 fps.
            let pattern: [CMTimeValue] = [25, 15, 20]
            var t: CMTimeValue = 0
            return (0..<frameCount).map { i in
                defer { t += pattern[i % pattern.count] }
                return CMTimeAdd(firstSampleOffset, CMTime(value: t, timescale: 600))
            }
        }
    }

    func videoEnd() -> CMTime {
        switch timing {
        case .constant(let fps):
            return CMTimeAdd(firstSampleOffset, CMTime(value: CMTimeValue(frameCount), timescale: fps))
        case .variable:
            let times = frameTimes()
            return CMTimeAdd(times.last ?? .zero, CMTime(value: 20, timescale: 600))
        }
    }
}

// MARK: - Pintura de quadros BGRA

/// Quadro BGRA em memória (origem no topo).
struct Canvas {
    let width: Int
    let height: Int
    var bytes: [UInt8]

    init(width: Int, height: Int, gray: UInt8) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: gray, count: width * height * 4)
        for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
    }

    mutating func fill(_ rect: CGRect, _ rgb: (r: UInt8, g: UInt8, b: UInt8)) {
        let x0 = max(0, Int(rect.minX)), x1 = min(width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(height, Int(rect.maxY))
        guard x0 < x1, y0 < y1 else { return }
        for y in y0..<y1 {
            var i = (y * width + x0) * 4
            for _ in x0..<x1 {
                bytes[i] = rgb.b; bytes[i + 1] = rgb.g; bytes[i + 2] = rgb.r; bytes[i + 3] = 255
                i += 4
            }
        }
    }

    /// Mapeia a imagem de exibição para o quadro codificado: para cada pixel
    /// codificado e, lê a exibição em T(e) (T = preferredTransform).
    func encoded(by rotation: FixtureRotation) -> Canvas {
        guard rotation != .none else { return self }
        let e = rotation.encodedSize(display: CGSize(width: width, height: height))
        let t = rotation.transform(encoded: e)
        var out = Canvas(width: Int(e.width), height: Int(e.height), gray: 0)
        for ey in 0..<out.height {
            for ex in 0..<out.width {
                let p = CGPoint(x: Double(ex) + 0.5, y: Double(ey) + 0.5).applying(t)
                let dx = min(max(Int(p.x.rounded(.down)), 0), width - 1)
                let dy = min(max(Int(p.y.rounded(.down)), 0), height - 1)
                let src = (dy * width + dx) * 4
                let dst = (ey * out.width + ex) * 4
                out.bytes[dst] = bytes[src]
                out.bytes[dst + 1] = bytes[src + 1]
                out.bytes[dst + 2] = bytes[src + 2]
                out.bytes[dst + 3] = 255
            }
        }
        return out
    }

    /// Reamostra na horizontal (vizinho mais próximo) para `newWidth`: a imagem
    /// de exibição vira o quadro codificado de um vídeo com PAR não quadrado.
    func squeezed(toWidth newWidth: Int) -> Canvas {
        guard newWidth != width else { return self }
        var out = Canvas(width: newWidth, height: height, gray: 0)
        for y in 0..<height {
            for ex in 0..<newWidth {
                let dx = min(width - 1, Int((Double(ex) + 0.5) * Double(width) / Double(newWidth)))
                let src = (y * width + dx) * 4
                let dst = (y * newWidth + ex) * 4
                out.bytes[dst] = bytes[src]
                out.bytes[dst + 1] = bytes[src + 1]
                out.bytes[dst + 2] = bytes[src + 2]
                out.bytes[dst + 3] = 255
            }
        }
        return out
    }

    static func markers(width: Int, height: Int) -> Canvas {
        var c = Canvas(width: width, height: height, gray: 128)
        let layout = MarkerLayout(width: Double(width), height: Double(height))
        for m in MarkerColor.allCases { c.fill(layout.rect(m), m.rgb) }
        return c
    }
}

/// Produz os quadros do fixture no pixel buffer do adaptor.
final class FramePainter {
    private let spec: VideoFixtureSpec
    private let base: Canvas
    private let layout: MarkerLayout
    private var rng: UInt64 = 0x9E37_79B9_7F4A_7C15

    init(spec: VideoFixtureSpec) {
        self.spec = spec
        layout = MarkerLayout(width: Double(spec.width), height: Double(spec.height))
        switch spec.content {
        case .markers:
            let display = Canvas.markers(width: spec.width, height: spec.height)
            if spec.pixelAspect != nil {
                base = display.squeezed(toWidth: Int(spec.encodedSize.width))
            } else {
                base = display.encoded(by: spec.rotation)
            }
        case .noise, .flatGray:
            let e = spec.encodedSize
            base = Canvas(width: Int(e.width), height: Int(e.height), gray: 128)
        }
    }

    func paint(_ pb: CVPixelBuffer, frameIndex: Int) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pb) else { return }
        let stride = CVPixelBufferGetBytesPerRow(pb)
        let rowBytes = base.width * 4
        let dst = baseAddress.assumingMemoryBound(to: UInt8.self)

        switch spec.content {
        case .noise:
            for y in 0..<base.height {
                let row = UnsafeMutableRawPointer(dst + y * stride).assumingMemoryBound(to: UInt64.self)
                for i in 0..<(rowBytes / 8) {
                    rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
                    row[i] = rng
                }
            }
        case .markers(let counter):
            base.bytes.withUnsafeBufferPointer { src in
                for y in 0..<base.height {
                    (dst + y * stride).update(from: src.baseAddress! + y * rowBytes, count: rowBytes)
                }
            }
            // O contador só é desenhado sem rotação (os testes de rotação não o leem).
            if counter, spec.rotation == .none, spec.pixelAspect == nil {
                for i in 0..<MarkerLayout.cellCount {
                    let bit = (frameIndex >> (MarkerLayout.cellCount - 1 - i)) & 1
                    let value: UInt8 = bit == 1 ? 255 : 0
                    let r = layout.cellRect(i)
                    for y in Int(r.minY)..<Int(r.maxY) {
                        let row = dst + y * stride
                        for x in Int(r.minX)..<Int(r.maxX) {
                            row[x * 4] = value; row[x * 4 + 1] = value; row[x * 4 + 2] = value; row[x * 4 + 3] = 255
                        }
                    }
                }
            }
        case .flatGray:
            base.bytes.withUnsafeBufferPointer { src in
                for y in 0..<base.height {
                    (dst + y * stride).update(from: src.baseAddress! + y * rowBytes, count: rowBytes)
                }
            }
        }
    }
}

// MARK: - Gerador

enum FixtureGenerator {

    static let color709: [String: Any] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
    ]

    /// Gera um vídeo conforme `spec` em `directory/name.<ext>`.
    static func makeVideo(_ spec: VideoFixtureSpec, in directory: URL, name: String) async throws -> URL {
        let ext = spec.fileType == .mp4 ? "mp4" : "mov"
        let url = directory.appendingPathComponent("\(name).\(ext)")
        let writer = try AVAssetWriter(outputURL: url, fileType: spec.fileType)
        let encoded = spec.encodedSize

        var settings: [String: Any] = [
            AVVideoCodecKey: spec.codec,
            AVVideoWidthKey: Int(encoded.width),
            AVVideoHeightKey: Int(encoded.height)
        ]
        if let par = spec.pixelAspect {
            settings[AVVideoPixelAspectRatioKey] = [
                AVVideoPixelAspectRatioHorizontalSpacingKey: par.h,
                AVVideoPixelAspectRatioVerticalSpacingKey: par.v
            ]
        }
        if spec.codec == .h264 || spec.codec == .hevc {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: spec.bitRate,
                AVVideoMaxKeyFrameIntervalKey: spec.keyFrameInterval
            ] as [String: Any]
            settings[AVVideoColorPropertiesKey] = color709
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.transform = spec.rotation.transform(encoded: encoded)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(encoded.width),
            kCVPixelBufferHeightKey as String: Int(encoded.height)
        ])
        writer.add(input)

        var audioInput: AVAssetWriterInput?
        var audioProducer: ToneProducer?
        if let audio = spec.audio {
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audio.writerSettings())
            aInput.expectsMediaDataInRealTime = false
            writer.add(aInput)
            audioInput = aInput
            audioProducer = try ToneProducer(spec: audio, startTime: spec.firstSampleOffset)
        }

        guard writer.startWriting() else { throw writer.error ?? FixtureError.writerFailed("startWriting") }
        writer.startSession(atSourceTime: .zero)

        let painter = FramePainter(spec: spec)
        let times = spec.frameTimes()
        let video = VideoProducer(adaptor: adaptor, painter: painter, times: times)

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await pumpInput(input, label: "fixture.video") { try video.next() } }
            if let audioInput, let audioProducer {
                group.addTask {
                    try await pumpInput(audioInput, label: "fixture.audio") {
                        guard let buffer = try audioProducer.next() else { return false }
                        return audioInput.append(buffer)
                    }
                }
            }
            try await group.waitForAll()
        }

        // Com áudio mais longo que o vídeo, não encerramos a sessão no fim do
        // vídeo (o endSession cortaria o áudio).
        let videoEnd = spec.videoEnd()
        let audioLonger = spec.audio.map { $0.duration > CMTimeGetSeconds(CMTimeSubtract(videoEnd, spec.firstSampleOffset)) } ?? false
        if !audioLonger {
            writer.endSession(atSourceTime: videoEnd)
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? FixtureError.writerFailed("finishWriting")
        }
        return url
    }

    /// Alimenta um input com requestMediaDataWhenReady até `produce` retornar false.
    static func pumpInput(_ input: AVAssetWriterInput, label: String,
                          produce: @escaping () throws -> Bool) async throws {
        let queue = DispatchQueue(label: label)
        let box = PumpBox(input: input, produce: produce)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let once = OnceBox(c)
            box.input.requestMediaDataWhenReady(on: queue) {
                while box.input.isReadyForMoreMediaData {
                    if once.done { return }
                    do {
                        if try !box.produce() {
                            box.input.markAsFinished()
                            once.resume(.success(()))
                            return
                        }
                    } catch {
                        box.input.markAsFinished()
                        once.resume(.failure(error))
                        return
                    }
                }
            }
        }
    }
}

final class VideoProducer: @unchecked Sendable {
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let painter: FramePainter
    private let times: [CMTime]
    private var index = 0

    init(adaptor: AVAssetWriterInputPixelBufferAdaptor, painter: FramePainter, times: [CMTime]) {
        self.adaptor = adaptor
        self.painter = painter
        self.times = times
    }

    func next() throws -> Bool {
        guard index < times.count else { return false }
        guard let pool = adaptor.pixelBufferPool else { throw FixtureError.poolUnavailable }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        guard let pb else { throw FixtureError.poolUnavailable }
        painter.paint(pb, frameIndex: index)
        guard adaptor.append(pb, withPresentationTime: times[index]) else {
            throw FixtureError.writerFailed("append vídeo \(index)")
        }
        index += 1
        return true
    }
}

final class PumpBox: @unchecked Sendable {
    let input: AVAssetWriterInput
    let produce: () throws -> Bool
    init(input: AVAssetWriterInput, produce: @escaping () throws -> Bool) {
        self.input = input
        self.produce = produce
    }
}

final class OnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var c: CheckedContinuation<Void, Error>?
    init(_ c: CheckedContinuation<Void, Error>) { self.c = c }
    var done: Bool { lock.lock(); defer { lock.unlock() }; return c == nil }
    func resume(_ r: Result<Void, Error>) {
        lock.lock(); let k = c; c = nil; lock.unlock()
        k?.resume(with: r)
    }
}

// MARK: - Conveniências

extension FixtureGenerator {
    /// Padrão de marcadores 16:9 com contador e GOP longo (10.3).
    static func markersLongGOP(seconds: Double, in dir: URL, name: String) async throws -> URL {
        var spec = VideoFixtureSpec()
        spec.frameCount = Int((seconds * 30).rounded())
        spec.keyFrameInterval = 300
        return try await makeVideo(spec, in: dir, name: name)
    }

    static func markers(width: Int, height: Int, frames: Int = 90, in dir: URL, name: String,
                        rotation: FixtureRotation = .none) async throws -> URL {
        var spec = VideoFixtureSpec()
        spec.width = width
        spec.height = height
        spec.frameCount = frames
        spec.rotation = rotation
        spec.content = .markers(counter: rotation == .none)
        return try await makeVideo(spec, in: dir, name: name)
    }
}
