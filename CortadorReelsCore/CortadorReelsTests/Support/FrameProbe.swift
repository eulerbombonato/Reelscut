import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CryptoKit
import XCTest

// MARK: - Posições esperadas (independente do Reframer)

/// Função pura DO TESTE: posição no clipe = posição na origem × escala + deslocamento.
/// Não chama código de produção (critério 10.1). Os números do Reels são
/// repetidos aqui de propósito, como especificação independente.
enum ExpectedPositions {
    static let outputWidth = 2160.0
    static let outputHeight = 3840.0

    enum Mode { case corteCentral, fundoDesfocado }

    struct Mapping {
        let scale: Double
        let dx: Double
        let dy: Double

        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: Double(p.x) * scale + dx, y: Double(p.y) * scale + dy)
        }

        func rect(_ r: CGRect) -> CGRect {
            CGRect(x: Double(r.minX) * scale + dx, y: Double(r.minY) * scale + dy,
                   width: Double(r.width) * scale, height: Double(r.height) * scale)
        }
    }

    /// - Fundo desfocado: deslocamento = canto do primeiro plano no clipe.
    /// - Corte central: deslocamento = −(início da área mantida na origem) × escala.
    static func mapping(sourceWidth w: Double, sourceHeight h: Double, mode: Mode) -> Mapping {
        switch mode {
        case .fundoDesfocado:
            let s = min(outputWidth / w, outputHeight / h)
            return Mapping(scale: s, dx: (outputWidth - w * s) / 2, dy: (outputHeight - h * s) / 2)
        case .corteCentral:
            let s = max(outputWidth / w, outputHeight / h)
            let keptStartX = (w - outputWidth / s) / 2
            let keptStartY = (h - outputHeight / s) / 2
            return Mapping(scale: s, dx: -keptStartX * s, dy: -keptStartY * s)
        }
    }
}

// MARK: - Quadro decodificado (420v, 8 bits, video range)

struct DecodedFrame {
    let width: Int
    let height: Int
    let y: [UInt8]
    let yStride: Int
    let cbcr: [UInt8]
    let cStride: Int
    let pts: CMTime

    init?(sample: CMSampleBuffer) {
        guard let pb = CMSampleBufferGetImageBuffer(sample) else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pb) >= 2,
              let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
        width = CVPixelBufferGetWidthOfPlane(pb, 0)
        height = CVPixelBufferGetHeightOfPlane(pb, 0)
        yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let cHeight = CVPixelBufferGetHeightOfPlane(pb, 1)
        y = Array(UnsafeBufferPointer(start: yBase.assumingMemoryBound(to: UInt8.self), count: yStride * height))
        cbcr = Array(UnsafeBufferPointer(start: cBase.assumingMemoryBound(to: UInt8.self), count: cStride * cHeight))
        pts = CMSampleBufferGetPresentationTimeStamp(sample)
    }

    func luma(_ x: Int, _ yy: Int) -> UInt8 {
        let cx = min(max(x, 0), width - 1)
        let cy = min(max(yy, 0), height - 1)
        return y[cy * yStride + cx]
    }

    private func clamped(_ rect: CGRect) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let x0 = max(0, Int(rect.minX.rounded(.down)))
        let y0 = max(0, Int(rect.minY.rounded(.down)))
        let x1 = min(width, Int(rect.maxX.rounded(.up)))
        let y1 = min(height, Int(rect.maxY.rounded(.up)))
        return (x0, y0, max(x0, x1), max(y0, y1))
    }

    func meanLuma(_ rect: CGRect) -> Double {
        let r = clamped(rect)
        var sum = 0.0, count = 0.0
        for yy in r.y0..<r.y1 {
            for x in r.x0..<r.x1 {
                sum += Double(y[yy * yStride + x])
                count += 1
            }
        }
        return count > 0 ? sum / count : 0
    }

    func meanChroma(_ rect: CGRect) -> (cb: Double, cr: Double) {
        let r = clamped(rect)
        var cb = 0.0, cr = 0.0, count = 0.0
        for yy in (r.y0 / 2)..<max(r.y0 / 2 + 1, r.y1 / 2) {
            for x in (r.x0 / 2)..<max(r.x0 / 2 + 1, r.x1 / 2) {
                let i = yy * cStride + x * 2
                guard i + 1 < cbcr.count else { continue }
                cb += Double(cbcr[i])
                cr += Double(cbcr[i + 1])
                count += 1
            }
        }
        return count > 0 ? (cb / count, cr / count) : (128, 128)
    }

    static func centeredSquare(_ center: CGPoint, side: Double) -> CGRect {
        CGRect(x: Double(center.x) - side / 2, y: Double(center.y) - side / 2, width: side, height: side)
    }
}

struct VideoReadout {
    let frameCount: Int
    let first: DecodedFrame?
    let second: DecodedFrame?
    let last: DecodedFrame?
    let presentationTimes: [CMTime]
}

struct CompressedReadout {
    let presentationTimes: [CMTime]
    let syncFlags: [Bool]
    let totalBytes: Int
}

struct AudioReadout {
    let left: [Float]
    let right: [Float]
    let sampleRate: Double

    static func dBFS(_ value: Float) -> Double {
        value <= 0 ? -200 : 20 * log10(Double(value))
    }

    func peak(_ samples: ArraySlice<Float>) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }

    func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return (sum / Double(samples.count)).squareRoot()
    }
}

enum ProbeError: Error { case noTrack, readerFailed }

enum FrameProbe {
    static let outputWidth = ExpectedPositions.outputWidth
    static let outputHeight = ExpectedPositions.outputHeight

    // MARK: Vídeo decodificado

    static func readVideo(_ url: URL) async throws -> VideoReadout {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ProbeError.noTrack }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ProbeError.readerFailed }

        var count = 0
        var first: DecodedFrame?
        var second: DecodedFrame?
        var lastSample: CMSampleBuffer?
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0, CMSampleBufferGetImageBuffer(sample) != nil else { continue }
            count += 1
            times.append(CMSampleBufferGetPresentationTimeStamp(sample))
            if count == 1 { first = DecodedFrame(sample: sample) }
            if count == 2 { second = DecodedFrame(sample: sample) }
            lastSample = sample
        }
        if reader.status == .failed { throw reader.error ?? ProbeError.readerFailed }
        let last = lastSample.flatMap { DecodedFrame(sample: $0) }
        return VideoReadout(frameCount: count, first: first, second: second, last: last, presentationTimes: times)
    }

    // MARK: Amostras comprimidas (ordem de decodificação)

    static func readCompressedVideo(_ url: URL) async throws -> CompressedReadout {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ProbeError.noTrack }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ProbeError.readerFailed }
        var times: [CMTime] = []
        var sync: [Bool] = []
        var bytes = 0
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            times.append(CMSampleBufferGetPresentationTimeStamp(sample))
            bytes += CMSampleBufferGetTotalSampleSize(sample)
            var isSync = true
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
               let notSync = attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool {
                isSync = !notSync
            }
            sync.append(isSync)
        }
        if reader.status == .failed { throw reader.error ?? ProbeError.readerFailed }
        return CompressedReadout(presentationTimes: times, syncFlags: sync, totalBytes: bytes)
    }

    // MARK: Áudio (Float32 intercalado, 2 canais)

    static func readAudio(_ url: URL) async throws -> AudioReadout {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw ProbeError.noTrack }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ProbeError.readerFailed }
        var left: [Float] = []
        var right: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var floats = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            _ = floats.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            var i = 0
            while i + 1 < floats.count {
                left.append(floats[i])
                right.append(floats[i + 1])
                i += 2
            }
        }
        if reader.status == .failed { throw reader.error ?? ProbeError.readerFailed }
        return AudioReadout(left: left, right: right, sampleRate: 48_000)
    }

    // MARK: Contador binário e marcadores

    /// Lê o contador pela média do centro das células (MSB à esquerda).
    static func readCounter(_ frame: DecodedFrame, cellCenters: [CGPoint], sampleSide: Double = 6) -> Int {
        cellCenters.reduce(0) { value, center in
            let luma = frame.meanLuma(DecodedFrame.centeredSquare(center, side: sampleSide))
            return (value << 1) | (luma > 128 ? 1 : 0)
        }
    }

    /// Mede o marcador a partir do centro esperado: corrida de pixels com
    /// luma ≥ limiar na linha e na coluna do centro. Nil se o centro não é marcador.
    static func measureMarker(_ frame: DecodedFrame, expectedCenter c: CGPoint, threshold: UInt8 = 155) -> CGRect? {
        let cx = Int(Double(c.x).rounded())
        let cy = Int(Double(c.y).rounded())
        guard cx >= 0, cy >= 0, cx < frame.width, cy < frame.height,
              frame.luma(cx, cy) >= threshold else { return nil }
        var left = cx, right = cx, top = cy, bottom = cy
        while left > 0, frame.luma(left - 1, cy) >= threshold { left -= 1 }
        while right < frame.width - 1, frame.luma(right + 1, cy) >= threshold { right += 1 }
        while top > 0, frame.luma(cx, top - 1) >= threshold { top -= 1 }
        while bottom < frame.height - 1, frame.luma(cx, bottom + 1) >= threshold { bottom += 1 }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    /// Classifica a cor do marcador pela crominância média (vizinho mais próximo).
    static func classifyMarker(_ frame: DecodedFrame, rect: CGRect) -> MarkerColor {
        let inner = rect.insetBy(dx: rect.width * 0.25, dy: rect.height * 0.25)
        let (cb, cr) = frame.meanChroma(inner)
        return MarkerColor.allCases.min { a, b in
            let ea = a.expectedChroma709, eb = b.expectedChroma709
            let da = (ea.cb - cb) * (ea.cb - cb) + (ea.cr - cr) * (ea.cr - cr)
            let db = (eb.cb - cb) * (eb.cb - cb) + (eb.cr - cr) * (eb.cr - cr)
            return da < db
        } ?? .center
    }

    // MARK: Arquivo

    /// Tipos dos átomos de topo do arquivo (para verificar moov antes de mdat).
    static func topLevelAtoms(_ url: URL) throws -> [String] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        var offset: UInt64 = 0
        var atoms: [String] = []
        while offset + 8 <= fileSize {
            try handle.seek(toOffset: offset)
            guard let header = try handle.read(upToCount: 16), header.count >= 8 else { break }
            let bytes = [UInt8](header)
            var size = UInt64(bytes[0]) << 24 | UInt64(bytes[1]) << 16 | UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            let type = String(bytes: bytes[4..<8], encoding: .ascii) ?? "????"
            if size == 1, bytes.count >= 16 {
                size = bytes[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            } else if size == 0 {
                size = fileSize - offset
            }
            atoms.append(type)
            guard size >= 8 else { break }
            offset += size
        }
        return atoms
    }

    /// SHA-256 (CryptoKit) do arquivo, em blocos.
    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
