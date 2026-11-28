import Foundation
import CoreGraphics

/// Modo de reenquadramento escolhido pelo usuário (6.3).
public enum ReframeMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case corteCentral
    case corteEsquerda
    case fundoDesfocado
    case webcamCentralizada

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .corteCentral: return "Corte central"
        case .corteEsquerda: return "Corte à esquerda"
        case .fundoDesfocado: return "Fundo desfocado"
        case .webcamCentralizada: return "Webcam centralizada"
        }
    }
}

/// Proporção de pixel (PixelAspectRatio), como no átomo `pasp`.
public struct PixelAspect: Sendable, Equatable {
    public let horizontalSpacing: Int
    public let verticalSpacing: Int

    public init(horizontalSpacing: Int, verticalSpacing: Int) {
        // Valores inválidos são tratados como pixel quadrado.
        if horizontalSpacing > 0, verticalSpacing > 0 {
            self.horizontalSpacing = horizontalSpacing
            self.verticalSpacing = verticalSpacing
        } else {
            self.horizontalSpacing = 1
            self.verticalSpacing = 1
        }
    }

    public static let square = PixelAspect(horizontalSpacing: 1, verticalSpacing: 1)

    public var ratio: Double { Double(horizontalSpacing) / Double(verticalSpacing) }
    public var isSquare: Bool { horizontalSpacing == verticalSpacing }
}

/// Geometria do reenquadramento. Todas as coordenadas têm origem no canto
/// SUPERIOR esquerdo (como na tabela de 6.3). A conversão para o sistema do
/// Core Image (origem embaixo) é feita em ReframerRendering.swift.
public struct ReframeGeometry: Sendable, Equatable {
    public enum Layout: String, Sendable, Equatable {
        case corteCentral
        case fundoDesfocado
    }

    /// Layout efetivo (entrada "já vertical" sempre usa corte central).
    public let layout: Layout
    /// Dimensão de exibição da origem (já orientada e com PAR corrigido).
    public let sourceSize: CGSize
    /// Escala uniforme para COBRIR a saída.
    public let coverScale: Double
    /// Área da origem mantida pelo corte central (dimensões arredondadas para par).
    public let keptSourceRect: CGRect
    /// Escala uniforme para CABER na saída.
    public let fitScale: Double
    /// Retângulo do primeiro plano no clipe (fundo desfocado), arredondado para par.
    public let foregroundRect: CGRect
    /// Tamanho da saída.
    public let outputSize: CGSize
    public let mode: ReframeMode
    public let webcamSourceRect: CGRect?
    public let webcamOutputRect: CGRect?
    public let webcamShape: WebcamCutoutShape
    public let webcamBorderEnabled: Bool
}

/// Geometria pura do reenquadramento (6.3). Sem AVFoundation e sem Core Image.
public struct Reframer: Sendable {
    public let profile: ExportProfile

    public init(profile: ExportProfile = .reels) {
        self.profile = profile
    }

    public var outputSize: CGSize {
        CGSize(width: profile.outputWidth, height: profile.outputHeight)
    }

    // MARK: Orientação e proporção de pixel (regra única, reutilizada pelo AssetInspector)

    /// `true` se a transformação gira 90° ou 270° (troca largura e altura).
    public static func isQuarterTurn(_ transform: CGAffineTransform) -> Bool {
        abs(transform.b) > abs(transform.a)
    }

    /// Dimensão de exibição: corrige o PAR (escala horizontal sobre o quadro
    /// codificado) e depois aplica a orientação do `preferredTransform`.
    /// - Parameter encodedSize: dimensões do quadro codificado
    ///   (CMVideoFormatDescriptionGetDimensions), não o `naturalSize` da faixa.
    public static func displaySize(encodedSize: CGSize,
                                   preferredTransform: CGAffineTransform,
                                   pixelAspect: PixelAspect) -> CGSize {
        let corrected = CGSize(width: encodedSize.width * CGFloat(pixelAspect.ratio),
                               height: encodedSize.height)
        if isQuarterTurn(preferredTransform) {
            return CGSize(width: corrected.height, height: corrected.width)
        }
        return corrected
    }

    /// Escala de correção do PAR já no espaço de EXIBIÇÃO (depois da orientação):
    /// a escala horizontal do quadro codificado vira vertical se houver giro de 90°/270°.
    public static func pixelAspectScaleInDisplay(pixelAspect: PixelAspect,
                                                 preferredTransform: CGAffineTransform) -> (x: CGFloat, y: CGFloat) {
        let r = CGFloat(pixelAspect.ratio)
        return isQuarterTurn(preferredTransform) ? (1, r) : (r, 1)
    }

    // MARK: Classificação

    /// Dentro de ±2% de 9:16.
    public func isAlreadyVertical(_ size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let ratio = Double(size.width / size.height)
        return abs(ratio / profile.targetAspectRatio - 1) <= profile.alreadyVerticalTolerance
    }

    // MARK: Geometria

    /// Arredonda para o número par mais próximo (607,5 → 608; 886,15 → 886).
    public static func roundToEven(_ value: Double) -> Double {
        (value / 2).rounded() * 2
    }

    public func geometry(for displaySize: CGSize,
                         requested mode: ReframeMode,
                         webcamCutout: WebcamCutout = .default) -> ReframeGeometry {
        let w = Double(displaySize.width)
        let h = Double(displaySize.height)
        let outW = Double(profile.outputWidth)
        let outH = Double(profile.outputHeight)

        let cover = max(outW / w, outH / h)
        let fit = min(outW / w, outH / h)

        let keptW = min(Self.roundToEven(outW / cover), w)
        let keptH = min(Self.roundToEven(outH / cover), h)
        let keptX = mode == .corteEsquerda ? 0 : (w - keptW) / 2
        let kept = CGRect(x: keptX, y: (h - keptH) / 2, width: keptW, height: keptH)

        let fgW = min(Self.roundToEven(w * fit), outW)
        let fgH = min(Self.roundToEven(h * fit), outH)
        let fg = CGRect(x: (outW - fgW) / 2, y: (outH - fgH) / 2, width: fgW, height: fgH)

        let cameraDiameter = min(max(webcamCutout.sourceDiameterFraction, 0.08), 0.8) * min(w, h)
        let cameraRadius = cameraDiameter / 2
        let cameraX = min(max(webcamCutout.centerX * w, cameraRadius), w - cameraRadius)
        let cameraY = min(max(webcamCutout.centerY * h, cameraRadius), h - cameraRadius)
        let cameraSourceRect = CGRect(x: cameraX - cameraRadius,
                                      y: cameraY - cameraRadius,
                                      width: cameraDiameter,
                                      height: cameraDiameter)
        let overlayDiameter = min(max(webcamCutout.outputDiameterFraction, 0.25), 0.7) * outW
        let outputCenterX = min(max(webcamCutout.outputCenterX * outW, overlayDiameter / 2),
                                outW - overlayDiameter / 2)
        let outputCenterY = min(max(webcamCutout.outputCenterY * outH, overlayDiameter / 2),
                                outH - overlayDiameter / 2)
        let cameraOutputRect = CGRect(x: outputCenterX - overlayDiameter / 2,
                                      y: outputCenterY - overlayDiameter / 2,
                                      width: overlayDiameter,
                                      height: overlayDiameter)

        let layout: ReframeGeometry.Layout
        if isAlreadyVertical(displaySize) {
            layout = .corteCentral
        } else {
            layout = (mode == .fundoDesfocado) ? .fundoDesfocado : .corteCentral
        }

        return ReframeGeometry(layout: layout,
                               sourceSize: displaySize,
                               coverScale: cover,
                               keptSourceRect: kept,
                               fitScale: fit,
                               foregroundRect: fg,
                               outputSize: outputSize,
                               mode: mode,
                               webcamSourceRect: mode == .webcamCentralizada ? cameraSourceRect : nil,
                               webcamOutputRect: mode == .webcamCentralizada ? cameraOutputRect : nil,
                               webcamShape: webcamCutout.shape,
                               webcamBorderEnabled: webcamCutout.borderEnabled)
    }
}
