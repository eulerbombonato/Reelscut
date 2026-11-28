import CoreGraphics
import CoreImage
import CoreText
import Foundation

enum CaptionOverlayError: Error, LocalizedError {
    case contextUnavailable
    case imageUnavailable
    case paragraphStyleUnavailable

    var errorDescription: String? {
        switch self {
        case .contextUnavailable: return "Não foi possível preparar a imagem da legenda."
        case .imageUnavailable: return "Não foi possível renderizar a legenda."
        case .paragraphStyleUnavailable: return "Não foi possível centralizar a legenda."
        }
    }
}

private final class CaptionImageCache: @unchecked Sendable {
    static let shared = CaptionImageCache()
    let images = NSCache<NSString, CGImage>()

    private init() {
        images.countLimit = 32
        images.totalCostLimit = 32 * 900 * 220 * 4
    }
}

enum CaptionOverlayRenderer {
    static func maximumWidth(outputWidth: CGFloat, centerX: Double) -> CGFloat {
        CGFloat(CaptionSettings.maximumTextWidth(outputWidth: Int(outputWidth), centerX: centerX))
    }

    static func image(text: String,
                      font: CaptionFont,
                      fontSize: Double = 50,
                      maxWidth: CGFloat = 900) throws -> CIImage {
        let width = Int(min(900, max(160, maxWidth.rounded(.down))))
        let resolvedFontSize = min(max(fontSize, 24), 96)
        let key = "\(font.rawValue):\(resolvedFontSize):\(width):\(text)" as NSString
        if let cached = CaptionImageCache.shared.images.object(forKey: key) {
            return CIImage(cgImage: cached)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
        let ctFont = CTFontCreateWithName(font.postScriptName as CFString, CGFloat(resolvedFontSize), nil)
        var alignment = CTTextAlignment.center
        guard let paragraphStyle = withUnsafeBytes(of: &alignment, { bytes -> CTParagraphStyle? in
            guard let baseAddress = bytes.baseAddress else { return nil }
            let setting = CTParagraphStyleSetting(spec: .alignment,
                                                  valueSize: MemoryLayout<CTTextAlignment>.size,
                                                  value: baseAddress)
            return CTParagraphStyleCreate([setting], 1)
        }) else {
            throw CaptionOverlayError.paragraphStyleUnavailable
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            NSAttributedString.Key(kCTStrokeColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            NSAttributedString.Key(kCTStrokeWidthAttributeName as String): -3.5,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle
        ]
        let attributedText = NSAttributedString(string: text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributedText)
        let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(), nil,
            CGSize(width: width - 40, height: 1000), nil)
        let height = min(1000, max(Int(ceil(suggestedSize.height)) + 40, Int(ceil(resolvedFontSize)) + 30))
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width * 4,
                                      space: colorSpace,
                                      bitmapInfo: bitmapInfo.rawValue) else {
            throw CaptionOverlayError.contextUnavailable
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let path = CGPath(rect: CGRect(x: 20, y: 10, width: width - 40, height: height - 20),
                          transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(), path, nil)
        CTFrameDraw(frame, context)

        guard let cgImage = context.makeImage() else { throw CaptionOverlayError.imageUnavailable }
        CaptionImageCache.shared.images.setObject(cgImage, forKey: key, cost: width * height * 4)
        return CIImage(cgImage: cgImage)
    }
}
