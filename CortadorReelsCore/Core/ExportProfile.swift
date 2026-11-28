import Foundation

/// Perfil de exportação do Instagram Reels (IDEIA.md v8, seção 5; robustez em 6.7).
///
/// É o ÚNICO lugar com os parâmetros numéricos do Reels. Nenhum outro arquivo
/// de produção deve repetir 2160, 3840, 30, 60, 40_000_000 etc.
///
/// Decisão documentada: este arquivo só importa Foundation. As chaves e
/// constantes AVFoundation/CoreMedia (AVVideoProfileLevelH264HighAutoLevel,
/// AVVideoColorPrimaries_ITU_R_709_2, CMTime...) são derivadas destes valores
/// numa extension em `ClipExporter.swift`.
public struct ExportProfile: Sendable, Equatable {

    public enum VideoCodec: String, Sendable, Equatable {
        /// H.264 perfil High, nível automático (AVVideoProfileLevelH264HighAutoLevel), 8 bits 4:2:0.
        case h264HighAutoLevel
    }

    public enum ColorStandard: String, Sendable, Equatable {
        /// Primárias, transferência e matriz ITU-R BT.709 (SDR).
        case itur709
    }

    public enum AudioFormat: String, Sendable, Equatable {
        case aacLC
    }

    // MARK: Contêiner
    /// Contêiner MP4 com `shouldOptimizeForNetworkUse = true` (moov antes de mdat).
    public let fileExtension: String
    public let optimizeForNetworkUse: Bool

    // MARK: Vídeo
    public let outputWidth: Int
    public let outputHeight: Int
    public let videoCodec: VideoCodec
    public let bitDepth: Int
    public let colorStandard: ColorStandard
    public let framesPerSecond: Int
    public let maxKeyFrameInterval: Int
    /// Alvo médio (não é piso).
    public let averageVideoBitRate: Int
    /// Teto aceito pelos critérios; usado na estimativa de espaço.
    public let maxAcceptedVideoBitRate: Int

    // MARK: Áudio
    public let audioFormat: AudioFormat
    public let audioSampleRate: Int
    public let audioChannels: Int
    public let audioBitRate: Int

    // MARK: Duração por clipe (segundos inteiros)
    public let minClipDuration: Int
    public let maxClipDuration: Int
    public let defaultClipDuration: Int
    /// Data da última verificação do limite do Reels (revisar periodicamente).
    public let lastVerified: String

    // MARK: Entrada (6.1)
    public let minInputHeight: Int
    /// Duração mínima de referência da entrada, em segundos.
    public let minInputDuration: Double
    /// Maior largura ou altura (codificada ou de exibição) aceita (6.1/6.7).
    public let maxInputDimension: Int

    // MARK: Reenquadramento (6.3)
    /// Tolerância relativa para considerar a entrada "já vertical" (±2% de 9:16).
    public let alreadyVerticalTolerance: Double
    /// Raio do CIGaussianBlur na escala reduzida.
    public let backgroundBlurRadius: Double
    /// Fator de redução do fundo antes do desfoque (1/4).
    public let backgroundDownscale: Double
    /// Largura da borda opcional da webcam na imagem de saída.
    public let webcamBorderWidth: Int

    // MARK: Processamento e saída (6.4, 6.5)
    public let maxConcurrentClips: Int
    /// Margem de segurança da estimativa de espaço, em porcentagem (110 = ×1,10).
    public let spaceSafetyPercent: Int
    /// Acima desta área codificada (px), 1 clipe por vez (6.7): 3840 × 2160.
    public let reducedConcurrencyPixelArea: Int
    /// Paralelismo reduzido (entrada acima de 4K ou estado térmico sério).
    public let reducedConcurrentClips: Int
    /// Janela da média móvel do tempo restante, em segundos (6.7).
    public let remainingTimeWindow: Double
    /// Amostras mínimas (em segundos) antes de mostrar o tempo restante.
    public let remainingTimeMinimumSpan: Double

    public static let reels = ExportProfile(
        fileExtension: "mp4",
        optimizeForNetworkUse: true,
        outputWidth: 2160,
        outputHeight: 3840,
        videoCodec: .h264HighAutoLevel,
        bitDepth: 8,
        colorStandard: .itur709,
        framesPerSecond: 30,
        maxKeyFrameInterval: 60,
        averageVideoBitRate: 40_000_000,
        maxAcceptedVideoBitRate: 80_000_000,
        audioFormat: .aacLC,
        audioSampleRate: 48_000,
        audioChannels: 2,
        audioBitRate: 128_000,
        minClipDuration: 3,
        maxClipDuration: 180,
        defaultClipDuration: 60,
        lastVerified: "2025-01",
        minInputHeight: 720,
        minInputDuration: 3.0,
        maxInputDimension: 8192,
        alreadyVerticalTolerance: 0.02,
        backgroundBlurRadius: 40,
        backgroundDownscale: 4,
        webcamBorderWidth: 16,
        maxConcurrentClips: 2,
        spaceSafetyPercent: 110,
        reducedConcurrencyPixelArea: 3840 * 2160,
        reducedConcurrentClips: 1,
        remainingTimeWindow: 20,
        remainingTimeMinimumSpan: 2
    )

    /// Faixa aceita para N (duração do clipe), limites inclusos.
    public var clipDurationRange: ClosedRange<Int> { minClipDuration...maxClipDuration }

    /// Proporção alvo (largura / altura) = 9:16.
    public var targetAspectRatio: Double { Double(outputWidth) / Double(outputHeight) }

    /// Amostras de áudio por quadro de vídeo (48 000 / 30 = 1600).
    public var audioSamplesPerFrame: Int { audioSampleRate / framesPerSecond }

    /// Limita uma duração de clipe à faixa aceita.
    public func clampClipDuration(_ value: Int) -> Int {
        min(max(value, minClipDuration), maxClipDuration)
    }
}
