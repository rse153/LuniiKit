import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Screen images for created stories: the user's pictures fitted to the 320×240 screen,
/// or a card with the title written on it.
public enum StoryArt {
    static let size = CGSize(width: ImageConverter.width, height: ImageConverter.height)

    /// Any image, scaled to fill the screen (centered crop), as PNG.
    public static func fitted(_ data: Data) throws -> Data {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ImageConverter.Failure.undecodable }
        return try render { ctx in
            let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
    }

    /// A white card with `title` in large black letters (the screen only shows 16 grays).
    public static func titleCard(_ title: String, subtitle: String? = nil) throws -> Data {
        try render { ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(4)
            ctx.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 10))
            var box = CGRect(origin: .zero, size: size).insetBy(dx: 24, dy: 22)
            if let subtitle, !subtitle.isEmpty {
                let sub = CGRect(x: box.minX, y: box.minY, width: box.width, height: 34)
                draw(subtitle, in: sub, maxSize: 20, ctx: ctx)
                box = CGRect(x: box.minX, y: sub.maxY, width: box.width, height: box.height - sub.height)
            }
            draw(title.isEmpty ? "?" : title, in: box, maxSize: 54, ctx: ctx)
        }
    }

    /// Draws text centered in `rect`, as large as fits.
    static func draw(_ text: String, in rect: CGRect, maxSize: CGFloat, ctx: CGContext) {
        var fontSize = maxSize
        while true {
            let font = CTFontCreateWithName("AvenirNext-Bold" as CFString, fontSize, nil)
            let para: CTParagraphStyle = {
                var align = CTTextAlignment.center
                return withUnsafeBytes(of: &align) { p in
                    var s = [CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: p.baseAddress!)]
                    return CTParagraphStyleCreate(&s, 1)
                }
            }()
            let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTParagraphStyleAttributeName: para,
                                          kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)]
            let str = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
            let setter = CTFramesetterCreateWithAttributedString(str)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: rect.width, height: .greatestFiniteMagnitude), nil)
            // Words must not be split: the longest one has to fit on a line.
            let longest = text.split(whereSeparator: \.isWhitespace).map { w -> CGFloat in
                let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, String(w) as CFString, attrs as CFDictionary)!)
                return CTLineGetTypographicBounds(line, nil, nil, nil)
            }.max() ?? 0
            if (fit.height <= rect.height && longest <= rect.width) || fontSize <= 12 {
                // CoreGraphics origin is bottom-left: center the text block vertically.
                let y = rect.minY + (rect.height - fit.height) / 2
                let frameRect = CGRect(x: rect.minX, y: size.height - y - fit.height, width: rect.width, height: fit.height + 2)
                let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: frameRect, transform: nil), nil)
                CTFrameDraw(frame, ctx)
                return
            }
            fontSize -= 2
        }
    }

    static func render(_ body: (CGContext) -> Void) throws -> Data {
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ImageConverter.Failure.undecodable }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        body(ctx)
        guard let image = ctx.makeImage() else { throw ImageConverter.Failure.undecodable }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { throw ImageConverter.Failure.undecodable }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ImageConverter.Failure.undecodable }
        return out as Data
    }
}
