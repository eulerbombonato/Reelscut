import Foundation
import CoreGraphics

/// Ponto ÚNICO de decisão sobre quem aplica o `preferredTransform` (5.1 item 6),
/// evitando rotação dupla.
///
/// A CONFIRMAR NO MAC pelo critério 14: o teste de caracterização
/// `ReframingTests.testCaracterizacaoOrientacaoDoSourceImage` informa se o
/// `request.sourceImage` do handler já chega orientado. Se o teste falhar,
/// troque `current` pelo valor que ele indicar.
public enum OrientationPolicy: String, Sendable, Equatable {
    /// O `request.sourceImage` já chega com o `preferredTransform` aplicado;
    /// o Reframer não aplica nada.
    case composicaoJaAplica
    /// O `request.sourceImage` chega no quadro codificado; o Reframer aplica a
    /// transformação (90°, 180°, 270°, espelhamento).
    case reframerAplica

    /// Padrão inicial (a confirmar no Mac pelo critério 14).
    public static let current: OrientationPolicy = .composicaoJaAplica

    /// Transformação a aplicar no Core Image, ou `nil` se a composição já aplica.
    public func coreImageTransform(for preferredTransform: CGAffineTransform) -> CGAffineTransform? {
        switch self {
        case .composicaoJaAplica:
            return nil
        case .reframerAplica:
            return Self.coreImageTransform(from: preferredTransform)
        }
    }

    /// Converte um `preferredTransform` (coordenadas com origem no topo, y para
    /// baixo) para o sistema do Core Image (origem embaixo, y para cima),
    /// conjugando pela reflexão vertical F = diag(1, -1): T' = F · T · F.
    /// A translação é descartada: o ReframerRendering normaliza a origem do
    /// extent depois de transformar.
    public static func coreImageTransform(from t: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(a: t.a, b: -t.b, c: -t.c, d: t.d, tx: 0, ty: 0)
    }
}
