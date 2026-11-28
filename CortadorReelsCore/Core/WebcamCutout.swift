import Foundation

public enum WebcamCutoutShape: String, Codable, CaseIterable, Identifiable, Sendable {
    case square
    case circular

    public var id: String { rawValue }
    public var title: String { self == .square ? "Quadrado" : "Redondo" }
    public var symbolName: String { self == .square ? "square" : "circle" }
}

/// Recorte da webcam na imagem de origem e tamanho da sobreposição.
/// Centro normalizado pelas dimensões do quadro; diâmetros pela menor dimensão.
public struct WebcamCutout: Codable, Equatable, Sendable {
    public var centerX: Double
    public var centerY: Double
    public var sourceDiameterFraction: Double
    public var outputDiameterFraction: Double
    public var outputCenterX: Double
    public var outputCenterY: Double
    public var shape: WebcamCutoutShape
    public var borderEnabled: Bool

    public init(centerX: Double = 0.18,
                centerY: Double = 0.5,
                sourceDiameterFraction: Double = 0.28,
                outputDiameterFraction: Double = 0.46,
                outputCenterX: Double = 0.5,
                outputCenterY: Double = 0.5,
                shape: WebcamCutoutShape = .circular,
                borderEnabled: Bool = false) {
        self.centerX = centerX
        self.centerY = centerY
        self.sourceDiameterFraction = sourceDiameterFraction
        self.outputDiameterFraction = outputDiameterFraction
        self.outputCenterX = outputCenterX
        self.outputCenterY = outputCenterY
        self.shape = shape
        self.borderEnabled = borderEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case centerX, centerY, sourceDiameterFraction, outputDiameterFraction
        case outputCenterX, outputCenterY, shape, borderEnabled
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(centerX: try values.decodeIfPresent(Double.self, forKey: .centerX) ?? 0.18,
                  centerY: try values.decodeIfPresent(Double.self, forKey: .centerY) ?? 0.5,
                  sourceDiameterFraction: try values.decodeIfPresent(Double.self, forKey: .sourceDiameterFraction) ?? 0.28,
                  outputDiameterFraction: try values.decodeIfPresent(Double.self, forKey: .outputDiameterFraction) ?? 0.46,
                  outputCenterX: try values.decodeIfPresent(Double.self, forKey: .outputCenterX) ?? 0.5,
                  outputCenterY: try values.decodeIfPresent(Double.self, forKey: .outputCenterY) ?? 0.5,
                  shape: try values.decodeIfPresent(WebcamCutoutShape.self, forKey: .shape) ?? .circular,
                  borderEnabled: try values.decodeIfPresent(Bool.self, forKey: .borderEnabled) ?? false)
    }

    public static let `default` = WebcamCutout()
}
