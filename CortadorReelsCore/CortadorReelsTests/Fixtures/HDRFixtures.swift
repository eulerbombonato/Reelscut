import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Fixtures HDR (10.1): HEVC Main10, BT.2020/HLG, 1920 × 1080, 5 s, 30 fps.
/// Pixel buffer 10 bits 4:2:0 video range ('x420'): valores nos 10 bits altos de cada UInt16.
enum HDRFixtures {
    static let width = 1920
    static let height = 1080
    static let frames = 150

    /// Sinal HLG normalizado (0–1) → código de luma 10 bits video range.
    static func lumaCode(_ signal: Double) -> UInt16 { UInt16((64 + 876 * signal).rounded()) }
    static func chromaCode(_ c: Double) -> UInt16 { UInt16((512 + 896 * c).rounded()) }

    /// HLG OETF (BT.2100) para luz de cena linear normalizada E ∈ [0, 1].
    static func hlgOETF(_ e: Double) -> Double {
        let a = 0.17883277, b = 1 - 4 * a, c = 0.5 - a * log(4 * a)
        return e <= 1.0 / 12 ? (3 * e).squareRoot() : a * log(12 * e - b) + c
    }

    /// Escada: fundo cinza HLG 50%; grade 2 × 2 de 200 × 200 (x 760–1160, y 340–740)
    /// com 50%, 75%, 90% e 100% em ordem de leitura.
    static let ladderSignals: [Double] = [0.50, 0.75, 0.90, 1.00]
    static let ladderOrigin = CGPoint(x: 760, y: 340)
    static let patchSide = 200.0

    static func patchRect(_ i: Int) -> CGRect {
        CGRect(x: Double(ladderOrigin.x) + Double(i % 2) * patchSide,
               y: Double(ladderOrigin.y) + Double(i / 2) * patchSide,
               width: patchSide, height: patchSide)
    }

    static func makeLadder(in dir: URL, name: String) async throws -> URL {
        try await make(in: dir, name: name) { x, y in
            for i in 0..<4 where patchRect(i).contains(CGPoint(x: x, y: y)) {
                return (lumaCode(ladderSignals[i]), 512, 512)
            }
            return (lumaCode(0.5), 512, 512)
        }
    }

    /// Verde primário BT.709 expresso em BT.2020: RGB linear (0,329; 0,920; 0,088) × k,
    /// com k tal que G = 1/12 (sinal HLG de 50%).
    static func gamutCodes() -> (y: UInt16, cb: UInt16, cr: UInt16) {
        let k = (1.0 / 12) / 0.920
        let r = hlgOETF(0.329 * k), g = hlgOETF(0.920 * k), b = hlgOETF(0.088 * k)
        // Matriz BT.2020 (não constante): Kr 0,2627, Kb 0,0593.
        let yy = 0.2627 * r + 0.6780 * g + 0.0593 * b
        let cb = (b - yy) / 1.8814
        let cr = (r - yy) / 1.4746
        return (lumaCode(yy), chromaCode(cb), chromaCode(cr))
    }

    static func makeGamutPatch(in dir: URL, name: String) async throws -> URL {
        let codes = gamutCodes()
        return try await make(in: dir, name: name) { _, _ in codes }
    }

    // MARK: HEVC 10 bits SDR (fatia 1.1, critério 27)

    /// Luma 10 bits do cinza uniforme (8 bits equivalente: 512 / 4 = 128).
    static let sdrGrayLuma10: UInt16 = 512

    /// HEVC Main10 BT.709 (SDR), 1920 × 1080, `frames` quadros a 30 fps,
    /// cinza uniforme. Lança `HEVC10Unavailable` se o encoder não aceitar a
    /// configuração (o teste vira XCTSkip, nunca aprovação).
    static func makeSDR10Bit(in dir: URL, name: String, frames: Int = 90) async throws -> URL {
        try await make(in: dir, name: name, color: .sdr709, frames: frames) { _, _ in
            (sdrGrayLuma10, 512, 512)
        }
    }

    struct HEVC10Unavailable: Error, CustomStringConvertible {
        let detail: String
        var description: String { "Encoder HEVC Main10 indisponível: \(detail)" }
    }

    enum FixtureColor {
        case hlg2020, sdr709

        var writerProperties: [String: Any] {
            switch self {
            case .hlg2020:
                return [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
            case .sdr709:
                return [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
            }
        }

        func attach(to frame: CVPixelBuffer) {
            switch self {
            case .hlg2020:
                CVBufferSetAttachment(frame, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(frame, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
                CVBufferSetAttachment(frame, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            case .sdr709:
                CVBufferSetAttachment(frame, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(frame, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(frame, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            }
        }
    }

    // MARK: Gravação

    private static func make(in dir: URL, name: String,
                             color: FixtureColor = .hlg2020,
                             frames: Int = HDRFixtures.frames,
                             pixel: @escaping (Double, Double) -> (UInt16, UInt16, UInt16)) async throws -> URL {
        let url = dir.appendingPathComponent("\(name).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoAverageBitRateKey: 10_000_000
            ] as [String: Any],
            AVVideoColorPropertiesKey: color.writerProperties
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else {
            throw HEVC10Unavailable(detail: "canAdd recusou a configuração Main10")
        }
        writer.add(input)
        guard writer.startWriting() else {
            let detail = writer.error.map { "\($0)" } ?? "startWriting falhou"
            if color == .sdr709 { throw HEVC10Unavailable(detail: detail) }
            throw writer.error ?? FixtureError.writerFailed("HDR")
        }
        writer.startSession(atSourceTime: .zero)

        // Um único quadro estático, reutilizado em todos os instantes.
        guard let pool = adaptor.pixelBufferPool else { throw FixtureError.poolUnavailable }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &made)
        guard let frame = made else { throw FixtureError.poolUnavailable }
        fill(frame, pixel: pixel)
        color.attach(to: frame)

        let counter = FrameCounter()
        try await FixtureGenerator.pumpInput(input, label: "fixture.hdr") {
            let i = counter.next()
            guard i < frames else { return false }
            return adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: 30))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FixtureError.writerFailed("HDR") }
        return url
    }

    private static func fill(_ pb: CVPixelBuffer, pixel: (Double, Double) -> (UInt16, UInt16, UInt16)) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        for y in 0..<height {
            let row = (yBase + y * yStride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<width {
                row[x] = pixel(Double(x) + 0.5, Double(y) + 0.5).0 << 6
            }
        }
        for y in 0..<(height / 2) {
            let row = (cBase + y * cStride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<(width / 2) {
                let p = pixel(Double(x * 2) + 1, Double(y * 2) + 1)
                row[x * 2] = p.1 << 6
                row[x * 2 + 1] = p.2 << 6
            }
        }
    }
}

final class FrameCounter: @unchecked Sendable {
    private var value = 0
    func next() -> Int { defer { value += 1 }; return value }
}
