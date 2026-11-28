import Foundation

/// Um trecho do vídeo no grid de quadros de saída (30 fps).
/// `frameStart` é contado a partir do instante 0 da segmentação, que é o
/// `timeRange.start` da faixa de vídeo (não o zero do arquivo). A conversão
/// para CMTime (somando o `timeRange.start`) é feita no ClipExporter.
public struct ClipSegment: Sendable, Equatable, Hashable, Codable {
    /// Índice base 0; a numeração do arquivo final é `index + 1`.
    public let index: Int
    public let frameStart: Int
    public let frameCount: Int

    public init(index: Int, frameStart: Int, frameCount: Int) {
        self.index = index
        self.frameStart = frameStart
        self.frameCount = frameCount
    }

    /// Quadro final (exclusivo).
    public var frameEnd: Int { frameStart + frameCount }
}

public enum SegmenterError: Error, Equatable, LocalizedError {
    case duracaoDoClipeForaDaFaixa

    public var errorDescription: String? {
        switch self {
        case .duracaoDoClipeForaDaFaixa:
            let p = ExportProfile.reels
            return "A duração do clipe precisa estar entre \(p.minClipDuration) e \(p.maxClipDuration) segundos."
        }
    }
}

/// Corte temporal do modo automático (6.2). Lógica pura, sem AVFoundation.
public struct Segmenter: Sendable {
    public let profile: ExportProfile

    public init(profile: ExportProfile = .reels) {
        self.profile = profile
    }

    /// Total de quadros no grid de saída: piso(duração × fps), com aritmética
    /// inteira exata a partir de um tempo racional (valor/timescale, como CMTime).
    public func totalFrames(durationValue: Int64, timescale: Int32) -> Int {
        guard timescale > 0, durationValue > 0 else { return 0 }
        let fps = Int64(profile.framesPerSecond)
        let (product, overflow) = durationValue.multipliedReportingOverflow(by: fps)
        if !overflow {
            // Divisão inteira de não negativos = piso.
            return Int(product / Int64(timescale))
        }
        // Fallback (durações absurdas): ponto flutuante.
        return totalFrames(durationSeconds: Double(durationValue) / Double(timescale))
    }

    /// Variante em segundos. Usa uma pequena tolerância para que valores como
    /// 130,0 s não virem 3899,9999 quadros por erro de representação binária.
    public func totalFrames(durationSeconds: Double) -> Int {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return 0 }
        return Int((durationSeconds * Double(profile.framesPerSecond) + 1e-6).rounded(.down))
    }

    /// Divide `totalFrames` em clipes contíguos de N segundos.
    /// - Clipes de exatamente N × fps quadros, a partir do quadro 0.
    /// - O último fica com o restante (piso, já embutido em `totalFrames`);
    ///   se o restante for menor que a duração mínima (3 s), é descartado.
    /// - Duração ≤ N gera um único clipe com a duração total.
    public func segments(totalFrames: Int, clipDurationSeconds n: Int) throws -> [ClipSegment] {
        guard profile.clipDurationRange.contains(n) else {
            throw SegmenterError.duracaoDoClipeForaDaFaixa
        }
        let minFrames = profile.minClipDuration * profile.framesPerSecond
        guard totalFrames >= minFrames else { return [] }

        let perClip = n * profile.framesPerSecond
        if totalFrames <= perClip {
            return [ClipSegment(index: 0, frameStart: 0, frameCount: totalFrames)]
        }

        var result: [ClipSegment] = []
        var start = 0
        while totalFrames - start >= perClip {
            result.append(ClipSegment(index: result.count, frameStart: start, frameCount: perClip))
            start += perClip
        }
        let remainder = totalFrames - start
        if remainder >= minFrames {
            result.append(ClipSegment(index: result.count, frameStart: start, frameCount: remainder))
        }
        return result
    }
}
