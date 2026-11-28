import Foundation
import UniformTypeIdentifiers

/// Erros de validação da entrada (6.1), com mensagem em português para a interface.
public enum InputError: Error, LocalizedError, Equatable, Sendable {
    case conteinerNaoSuportado
    case semFaixaDeVideo
    case codecNaoSuportado
    case resolucaoNaoSuportada
    case alturaInsuficiente
    case duracaoInsuficiente

    public var errorDescription: String? {
        let p = ExportProfile.reels
        switch self {
        case .conteinerNaoSuportado:
            return "Formato de arquivo não suportado. Escolha um vídeo MP4 ou MOV."
        case .semFaixaDeVideo:
            return "Não foi possível ler uma faixa de vídeo neste arquivo."
        case .codecNaoSuportado:
            return "Codec de vídeo não suportado. Use vídeos H.264 ou HEVC."
        case .resolucaoNaoSuportada:
            return "Resolução não suportada: a largura e a altura do vídeo podem ter no máximo \(p.maxInputDimension) px."
        case .alturaInsuficiente:
            return "O vídeo precisa ter pelo menos \(p.minInputHeight) px de altura."
        case .duracaoInsuficiente:
            return "O vídeo precisa ter pelo menos \(Int(p.minInputDuration)) segundos."
        }
    }
}

/// Metadados extraídos do arquivo (pelo AssetInspector) sobre os quais as
/// regras são aplicadas. Permite testar as regras sem AVAsset.
public struct InputMetadata: Sendable, Equatable {
    public var contentType: UTType?
    public var hasReadableVideoTrack: Bool
    /// Subtipo de mídia do formato de vídeo (FourCC), ex.: 'avc1', 'hvc1'.
    public var videoCodec: UInt32?
    /// Altura de exibição já orientada e com PAR corrigido.
    public var displayHeight: Double
    /// Duração do `timeRange` da faixa de vídeo (após edit lists), em segundos.
    public var referenceDuration: Double
    /// Maior entre largura e altura, codificadas e de exibição (6.7). Zero =
    /// desconhecido (não reprova a regra de resolução).
    public var maxDimension: Double

    public init(contentType: UTType?,
                hasReadableVideoTrack: Bool,
                videoCodec: UInt32?,
                displayHeight: Double,
                referenceDuration: Double,
                maxDimension: Double = 0) {
        self.contentType = contentType
        self.hasReadableVideoTrack = hasReadableVideoTrack
        self.videoCodec = videoCodec
        self.displayHeight = displayHeight
        self.referenceDuration = referenceDuration
        self.maxDimension = maxDimension
    }
}

/// Regras de 6.1, aplicadas NA ORDEM da tabela. A primeira violada gera o erro.
public struct InputValidator: Sendable {
    public let profile: ExportProfile

    public init(profile: ExportProfile = .reels) {
        self.profile = profile
    }

    /// FourCC aceitos. Definidos aqui para manter o arquivo sem CoreMedia:
    /// 'avc1' = kCMVideoCodecType_H264, 'hvc1' = kCMVideoCodecType_HEVC.
    /// 'avc3' e 'hev1' são as variantes com parâmetros em banda dos mesmos codecs.
    public static let acceptedCodecs: Set<UInt32> = [
        fourCC("avc1"), fourCC("avc3"), fourCC("hvc1"), fourCC("hev1")
    ]

    public static func fourCC(_ s: String) -> UInt32 {
        s.utf8.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// Regra 1, isolada porque roda antes de abrir o AVAsset.
    public func isSupportedContainer(_ type: UTType?) -> Bool {
        guard let type else { return false }
        let isMovie = type.conforms(to: .mpeg4Movie) || type.conforms(to: .quickTimeMovie)
        // .m4a pertence à hierarquia MPEG-4, mas conforma a .audio.
        return isMovie && !type.conforms(to: .audio)
    }

    public func validate(_ m: InputMetadata) throws {
        guard isSupportedContainer(m.contentType) else {
            throw InputError.conteinerNaoSuportado
        }
        guard m.hasReadableVideoTrack else {
            throw InputError.semFaixaDeVideo
        }
        guard let codec = m.videoCodec, Self.acceptedCodecs.contains(codec) else {
            throw InputError.codecNaoSuportado
        }
        // 6.7: limite do decodificador/Metal. 8192 é aceito. Regra logo
        // depois do codec, antes da altura mínima.
        guard m.maxDimension <= Double(profile.maxInputDimension) + 1e-6 else {
            throw InputError.resolucaoNaoSuportada
        }
        // 720 é aceito. Tolerância mínima para alturas fracionárias após PAR.
        guard m.displayHeight + 1e-6 >= Double(profile.minInputHeight) else {
            throw InputError.alturaInsuficiente
        }
        // 3,0 s é aceito.
        guard m.referenceDuration + 1e-6 >= profile.minInputDuration else {
            throw InputError.duracaoInsuficiente
        }
    }
}
