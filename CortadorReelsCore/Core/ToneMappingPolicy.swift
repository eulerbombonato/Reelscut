import Foundation
import CoreImage

/// Ponto ÚNICO de decisão sobre o tone mapping de HDR (5.1 item 2).
///
/// A CONFIRMAR NO MAC pelos critérios 19 e 19b (`AudioColorTests`):
/// - se o pipeline padrão da composição passar, fica `padraoDaComposicao`;
/// - se não passar, troque `current` para `explicito`.
public enum ToneMappingPolicy: String, Sendable, Equatable {
    /// A conversão para SDR BT.709 fica a cargo da AVVideoComposition.
    case padraoDaComposicao
    /// O handler comprime os realces em luz linear antes da conversão para SDR.
    case explicito

    /// Padrão assumido (a confirmar pelo critério 19/19b).
    public static let current: ToneMappingPolicy = .padraoDaComposicao

    /// Joelho da curva em luz linear (1,0 = branco SDR no espaço extendedLinearSRGB).
    /// Abaixo do joelho a imagem não é alterada.
    static let knee: Float = 0.6

    public func apply(_ image: CIImage) -> CIImage {
        switch self {
        case .padraoDaComposicao:
            return image
        case .explicito:
            return Self.compressHighlights(image)
        }
    }

    /// Compressão de realces que preserva o matiz: sobre o maior canal m,
    /// f(m) = m se m ≤ k; f(m) = k + (1−k)·(m−k)/((m−k)+(1−k)) se m > k.
    /// f é contínua, estritamente crescente e tende a 1 (nada recorta no branco).
    /// A cor é escalada por f(m)/m.
    ///
    /// Ponto de incerteza (sem compilador): `CIColorKernel(source:)` com
    /// Core Image Kernel Language está obsoleto desde o macOS 10.14, mas
    /// continua funcional; gera aviso de obsolescência na compilação. A
    /// alternativa é um kernel Metal (exige configuração de build extra).
    static func compressHighlights(_ image: CIImage) -> CIImage {
        guard let kernel = kernel else {
            assertionFailure("Kernel de tone mapping não compilou")
            return image
        }
        return kernel.apply(extent: image.extent, arguments: [image, knee]) ?? image
    }

    private static let kernel: CIColorKernel? = CIColorKernel(source: """
    kernel vec4 cortadorReelsToneMap(__sample s, float k) {
        vec3 c = max(s.rgb, vec3(0.0));
        float m = max(c.r, max(c.g, c.b));
        if (m <= k) { return vec4(c, s.a); }
        float r = 1.0 - k;
        float over = m - k;
        float fm = k + r * (over / (over + r));
        return vec4(c * (fm / m), s.a);
    }
    """)
}
