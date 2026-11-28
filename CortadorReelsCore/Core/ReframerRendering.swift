import Foundation
import CoreGraphics
import CoreImage

public enum ReframerRenderingError: Error, LocalizedError {
    case circularMaskUnavailable

    public var errorDescription: String? {
        "Não foi possível criar a máscara circular da webcam."
    }
}

/// Parte Core Image do Reframer (6.3). Separada de Reframer.swift para que a
/// geometria continue pura (sem AVFoundation e sem Core Image).
///
/// Coordenadas: o Core Image tem origem embaixo. Os retângulos de
/// ReframeGeometry (origem no topo) são convertidos por `ciRect(topLeft:…)`.
public struct ReframerRenderer: Sendable {
    public let profile: ExportProfile

    public init(profile: ExportProfile = .reels) {
        self.profile = profile
    }

    private var outputRect: CGRect {
        CGRect(x: 0, y: 0, width: profile.outputWidth, height: profile.outputHeight)
    }

    /// Prepara a imagem de origem: orientação (só se a OrientationPolicy mandar)
    /// e correção de PixelAspectRatio (sempre, como escala horizontal do quadro
    /// codificado), terminando com o extent na origem (0, 0).
    public func prepareSource(_ image: CIImage,
                              orientation: CGAffineTransform?,
                              pixelAspectScale: (x: CGFloat, y: CGFloat)) -> CIImage {
        var result = Self.normalized(image)
        if let orientation {
            result = Self.normalized(result.transformed(by: orientation))
        }
        if pixelAspectScale.x != 1 || pixelAspectScale.y != 1 {
            result = Self.normalized(result.transformed(by: CGAffineTransform(scaleX: pixelAspectScale.x,
                                                                              y: pixelAspectScale.y)))
        }
        return result
    }

    /// Produz o quadro na resolução definida pelo perfil a partir da imagem preparada.
    public func render(_ source: CIImage, geometry: ReframeGeometry) throws -> CIImage {
        let src = Self.normalized(source)
        let out = outputRect

        // Os retângulos usados no render são os ARREDONDADOS PARA PAR de
        // ReframeGeometry (6.3: keptSourceRect e foregroundRect), não a escala
        // exata. A diferença entre as escalas horizontal e vertical resultante
        // é só o arredondamento da dimensão fracionária (< 1 px na dimensão
        // inteira, ex.: 607,5 → 608), dentro do que 6.3 manda arredondar.
        let base: CIImage
        switch geometry.layout {
        case .corteCentral:
            // Área mantida da origem (arredondada) esticada para a saída.
            // clampedToExtent evita borda translúcida na amostragem da borda.
            let kept = Self.ciRect(topLeft: geometry.keptSourceRect,
                                   containerHeight: Double(geometry.sourceSize.height))
            let cropped = Self.normalized(src.cropped(to: kept))
            base = Self.fill(cropped, into: out, containerHeight: Double(out.height))
                .cropped(to: out)

        case .fundoDesfocado:
            // Fundo: cover, reduzido a 1/4, clampedToExtent, CIGaussianBlur
            // (raio na escala reduzida), reampliado e recortado.
            let down = profile.backgroundDownscale
            let background = blurredBackground(src, geometry: geometry)
                .clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: down, y: down))
                .cropped(to: out)

            // Primeiro plano: fit, desenhado exatamente no foregroundRect
            // arredondado para par (ex.: 1080 × 608, y 656–1264), com bordas
            // em pixels inteiros. O fundo (desfocado) usa a escala exata.
            let fgRect = Self.ciRect(topLeft: geometry.foregroundRect,
                                     containerHeight: Double(out.height))
            let foreground = Self.fill(src, into: geometry.foregroundRect,
                                       containerHeight: Double(out.height))
                .cropped(to: fgRect)
            base = foreground.composited(over: background).cropped(to: out)
        }

        guard geometry.mode == .webcamCentralizada,
              let sourceRect = geometry.webcamSourceRect,
              let targetRect = geometry.webcamOutputRect else { return base }
        return try compositeWebcam(source: src, sourceRect: sourceRect, targetRect: targetRect,
                                   shape: geometry.webcamShape,
                                   borderEnabled: geometry.webcamBorderEnabled,
                                   over: base, sourceHeight: Double(geometry.sourceSize.height),
                                   outputHeight: Double(geometry.outputSize.height), outputRect: out)
    }

    private func compositeWebcam(source: CIImage,
                                 sourceRect: CGRect,
                                 targetRect: CGRect,
                                 shape: WebcamCutoutShape,
                                 borderEnabled: Bool,
                                 over base: CIImage,
                                 sourceHeight: Double,
                                 outputHeight: Double,
                                 outputRect: CGRect) throws -> CIImage {
        let sourceCI = Self.ciRect(topLeft: sourceRect, containerHeight: sourceHeight)
        let targetCI = Self.ciRect(topLeft: targetRect, containerHeight: outputHeight)
        let cutout = Self.normalized(source.cropped(to: sourceCI))
        let borderWidth = borderEnabled
            ? min(CGFloat(profile.webcamBorderWidth), targetCI.width * 0.05)
            : 0
        let innerTarget = targetRect.insetBy(dx: borderWidth, dy: borderWidth)
        let innerCI = Self.ciRect(topLeft: innerTarget, containerHeight: outputHeight)
        let camera = Self.fill(cutout, into: innerTarget, containerHeight: outputHeight)
            .cropped(to: innerCI)

        var background = base
        if borderEnabled {
            let border = CIImage(color: .white).cropped(to: targetCI)
            if shape == .circular {
                let mask = try circularMask(center: targetCI,
                                            radius: targetCI.width / 2,
                                            outputRect: outputRect)
                background = blend(border, over: base, mask: mask, outputRect: outputRect)
            } else {
                background = border.composited(over: base).cropped(to: outputRect)
            }
        }

        guard shape == .circular else {
            return camera.composited(over: background).cropped(to: outputRect)
        }
        let mask = try circularMask(center: innerCI, radius: innerCI.width / 2, outputRect: outputRect)
        return blend(camera, over: background, mask: mask, outputRect: outputRect)
    }

    private func circularMask(center rect: CGRect, radius: CGFloat, outputRect: CGRect) throws -> CIImage {
        guard let radialGradient = CIFilter(name: "CIRadialGradient") else {
            throw ReframerRenderingError.circularMaskUnavailable
        }
        radialGradient.setValue(CIVector(x: rect.midX, y: rect.midY), forKey: "inputCenter")
        radialGradient.setValue(radius - 0.5, forKey: "inputRadius0")
        radialGradient.setValue(radius + 0.5, forKey: "inputRadius1")
        radialGradient.setValue(CIColor.white, forKey: "inputColor0")
        radialGradient.setValue(CIColor.clear, forKey: "inputColor1")
        guard let gradient = radialGradient.outputImage else {
            throw ReframerRenderingError.circularMaskUnavailable
        }
        return gradient.cropped(to: outputRect)
    }

    private func blend(_ foreground: CIImage,
                       over background: CIImage,
                       mask: CIImage,
                       outputRect: CGRect) -> CIImage {
        foreground.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: mask
        ]).cropped(to: outputRect)
    }

    /// Tamanho da imagem em que o fundo é desfocado: a saída reduzida,
    /// independente da resolução de entrada (6.7).
    public var backgroundWorkingSize: CGSize {
        let down = profile.backgroundDownscale
        return CGSize(width: Double(profile.outputWidth) / down, height: Double(profile.outputHeight) / down)
    }

    /// Fundo desfocado ANTES da reampliação, recortado em
    /// `backgroundWorkingSize`. A origem é amostrada direto na escala reduzida
    /// (coverScale / 4), evitando buffers no tamanho da entrada (6.7).
    public func blurredBackground(_ source: CIImage, geometry: ReframeGeometry) -> CIImage {
        let src = Self.normalized(source)
        let size = backgroundWorkingSize
        let rect = CGRect(origin: .zero, size: size)
        let reduced = Self.centered(src, scale: geometry.coverScale / profile.backgroundDownscale, in: size)
            .cropped(to: rect)
            .clampedToExtent()
        return reduced
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: profile.backgroundBlurRadius])
            .cropped(to: rect)
    }

    // MARK: Auxiliares

    /// Converte um retângulo com origem no TOPO (ReframeGeometry) para o
    /// sistema do Core Image (origem embaixo) dentro de um contêiner de altura dada.
    static func ciRect(topLeft r: CGRect, containerHeight: Double) -> CGRect {
        CGRect(x: r.minX, y: CGFloat(containerHeight) - r.maxY, width: r.width, height: r.height)
    }

    /// Escala `image` (extent na origem) para ocupar exatamente `topLeftRect`
    /// (origem no topo) e posiciona no sistema do Core Image. A imagem é
    /// estendida pela borda (clampedToExtent) para que as bordas do retângulo
    /// não fiquem translúcidas; o chamador recorta.
    static func fill(_ image: CIImage, into topLeftRect: CGRect, containerHeight: Double) -> CIImage {
        let src = normalized(image)
        let e = src.extent
        guard e.width > 0, e.height > 0, e.width.isFinite, e.height.isFinite else { return src }
        let target = ciRect(topLeft: topLeftRect, containerHeight: containerHeight)
        let sx = target.width / e.width
        let sy = target.height / e.height
        return src.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
    }

    /// Escala uniformemente e centraliza a imagem numa área `size` com origem (0, 0).
    static func centered(_ image: CIImage, scale: Double, in size: CGSize) -> CIImage {
        let s = CGFloat(scale)
        let scaled = normalized(image).transformed(by: CGAffineTransform(scaleX: s, y: s))
        let dx = (size.width - scaled.extent.width) / 2
        let dy = (size.height - scaled.extent.height) / 2
        return scaled.transformed(by: CGAffineTransform(translationX: dx - scaled.extent.minX,
                                                        y: dy - scaled.extent.minY))
    }

    /// Move o extent para começar em (0, 0).
    static func normalized(_ image: CIImage) -> CIImage {
        let e = image.extent
        guard e.minX != 0 || e.minY != 0, e.minX.isFinite, e.minY.isFinite else { return image }
        return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }
}
