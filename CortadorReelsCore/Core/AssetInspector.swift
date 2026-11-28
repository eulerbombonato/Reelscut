import Foundation
import AVFoundation
import CoreMedia
import UniformTypeIdentifiers

/// Fatos da faixa de vídeo usados pela validação e pelo ClipExporter.
/// Centraliza a leitura para não duplicar a regra de orientação/PAR.
public struct VideoTrackFacts: Sendable {
    /// Dimensões do quadro codificado (do CMFormatDescription).
    public let encodedSize: CGSize
    public let preferredTransform: CGAffineTransform
    public let pixelAspect: PixelAspect
    public let codec: UInt32?
    /// `timeRange` da faixa após edit lists.
    public let timeRange: CMTimeRange

    /// Dimensão de exibição já orientada e com PAR corrigido (regra do Reframer).
    public var displaySize: CGSize {
        Reframer.displaySize(encodedSize: encodedSize,
                             preferredTransform: preferredTransform,
                             pixelAspect: pixelAspect)
    }

    /// Maior entre largura e altura, codificadas e de exibição (regra 6.1/6.7).
    public var maxDimension: Double {
        let d = displaySize
        return Double(max(encodedSize.width, encodedSize.height, d.width, d.height))
    }

    /// Área do quadro codificado, em pixels (paralelismo adaptativo, 6.7).
    public var encodedPixelArea: Int {
        Int(encodedSize.width.rounded()) * Int(encodedSize.height.rounded())
    }

    /// Carrega os fatos com a API assíncrona de AVFoundation (macOS 13+).
    ///
    /// Ponto de incerteza: usa as dimensões do CMFormatDescription em vez do
    /// `naturalSize`, porque em QuickTime o `naturalSize` pode refletir o
    /// `tkhd` (às vezes já corrigido por PAR), o que causaria correção dupla.
    /// Se não houver format description, cai para o `naturalSize`.
    public static func load(from track: AVAssetTrack) async throws -> VideoTrackFacts {
        let (naturalSize, transform, formats, range) = try await track.load(
            .naturalSize, .preferredTransform, .formatDescriptions, .timeRange)

        var encoded = naturalSize
        var codec: UInt32?
        var par = PixelAspect.square
        if let desc = formats.first {
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            if dims.width > 0, dims.height > 0 {
                encoded = CGSize(width: Int(dims.width), height: Int(dims.height))
            }
            codec = CMFormatDescriptionGetMediaSubType(desc)
            if let ext = CMFormatDescriptionGetExtension(
                desc, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [String: Any] {
                let h = (ext[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? NSNumber)?.intValue ?? 1
                let v = (ext[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? NSNumber)?.intValue ?? 1
                par = PixelAspect(horizontalSpacing: h, verticalSpacing: v)
            }
        }
        return VideoTrackFacts(encodedSize: encoded,
                               preferredTransform: transform,
                               pixelAspect: par,
                               codec: codec,
                               timeRange: range)
    }
}

/// Resultado da inspeção de um arquivo válido.
public struct ValidatedInput: Sendable {
    public let url: URL
    public let metadata: InputMetadata
    public let facts: VideoTrackFacts
    /// Total de quadros no grid de 30 fps: piso(duração de referência × 30).
    public let totalFrames: Int

    /// Nome original sem extensão (base dos nomes de saída).
    public var originalBaseName: String { url.deletingPathExtension().lastPathComponent }
}

/// Extrai `InputMetadata` de uma URL e aplica o InputValidator.
/// Todo o AVFoundation da validação fica isolado aqui.
public struct AssetInspector: Sendable {
    public let validator: InputValidator
    public let segmenter: Segmenter

    public init(profile: ExportProfile = .reels) {
        self.validator = InputValidator(profile: profile)
        self.segmenter = Segmenter(profile: profile)
    }

    /// Tipo do arquivo pelo sistema; se indisponível, pela extensão.
    public static func contentType(of url: URL) -> UTType? {
        if let values = try? url.resourceValues(forKeys: [.contentTypeKey]), let type = values.contentType {
            return type
        }
        return UTType(filenameExtension: url.pathExtension)
    }

    /// Valida na ordem da tabela de 6.1; lança `InputError`.
    public func validate(url: URL) async throws -> ValidatedInput {
        let type = Self.contentType(of: url)
        // Regra 1 antes de abrir o AVAsset (um .avi nem chega a ser aberto).
        guard validator.isSupportedContainer(type) else {
            throw InputError.conteinerNaoSuportado
        }

        let asset = AVURLAsset(url: url)
        let facts: VideoTrackFacts?
        do {
            let readable = try await asset.load(.isReadable)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            if readable, let track = tracks.first {
                facts = try await VideoTrackFacts.load(from: track)
            } else {
                facts = nil
            }
        } catch {
            // Arquivo que não abre como AVAsset (ex.: texto renomeado para .mp4)
            // é exatamente o caso "semFaixaDeVideo" da tabela; não é supressão.
            facts = nil
        }

        let metadata = InputMetadata(
            contentType: type,
            hasReadableVideoTrack: facts != nil,
            videoCodec: facts?.codec,
            displayHeight: Double(facts?.displaySize.height ?? 0),
            referenceDuration: facts.map { CMTimeGetSeconds($0.timeRange.duration) } ?? 0,
            maxDimension: facts?.maxDimension ?? 0)

        try validator.validate(metadata)

        guard let facts else { throw InputError.semFaixaDeVideo }
        let duration = facts.timeRange.duration
        let frames = segmenter.totalFrames(durationValue: duration.value, timescale: duration.timescale)
        return ValidatedInput(url: url, metadata: metadata, facts: facts, totalFrames: frames)
    }
}
