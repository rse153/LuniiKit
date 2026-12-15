import CoreGraphics
import Foundation
import ImageIO

/// Flam thumbnail format: "liff" + width/height (u32 BE) + 0xA2, then 0xFE + RGB565 (LE) per pixel.
public enum LIFF {
    public static let maxSide = 104

    public static func encode(_ imageData: Data) throws -> Data {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ImageConverter.Failure.undecodable }
        // Same as PIL's thumbnail(): keep aspect ratio, never upscale.
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var out = Data("liff".utf8)
        out.append(contentsOf: withUnsafeBytes(of: UInt32(w).bigEndian, Array.init))
        out.append(contentsOf: withUnsafeBytes(of: UInt32(h).bigEndian, Array.init))
        out.append(0xA2)
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = UInt16(px[i]) * 32 / 256, g = UInt16(px[i + 1]) * 64 / 256, b = UInt16(px[i + 2]) * 32 / 256
            let v = r << 11 | g << 5 | b
            out.append(0xFE)
            out.appendLE(v)
        }
        out.append(Data(count: 7))
        out.append(1)
        return out
    }
}
