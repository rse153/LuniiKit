import CoreGraphics
import Foundation
import ImageIO

/// Converts any image into the format Lunii screens expect: 320×240, 16 grays, BMP RLE4.
public enum ImageConverter {
    public static let width = 320
    public static let height = 240

    public enum Failure: Error, LocalizedError {
        case undecodable
        public var errorDescription: String? { "Image illisible ou format non pris en charge." }
    }

    /// True if `data` already is a 320×240 4-bit RLE4 bitmap.
    public static func isLuniiBitmap(_ data: Data) -> Bool {
        guard data.count > 54, data[0] == 0x42, data[1] == 0x4D else { return false }
        return data.int32LE(at: 18) == Int32(width) && abs(data.int32LE(at: 22)) == Int32(height)
            && data.uint16LE(at: 28) == 4 && data.uint32LE(at: 30) == 2
    }

    public static func toLuniiBitmap(_ data: Data) throws -> Data {
        if isLuniiBitmap(data) { return data }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw Failure.undecodable }
        return encodeRLE4(grayLevels(of: image))
    }

    /// 4-bit gray level for every pixel, rows top to bottom.
    static func grayLevels(of image: CGImage) -> [[UInt8]] {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        pixels.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (0..<height).map { y in
            (0..<width).map { x in
                let i = y * bytesPerRow + x * 4
                let g = (Double(pixels[i]) * 0.299 + Double(pixels[i + 1]) * 0.587 + Double(pixels[i + 2]) * 0.114) / 16
                return UInt8(min(15, Int(g)))
            }
        }
    }

    /// Encodes rows (top to bottom) as a bottom-up BMP with RLE4 compression and a gray palette.
    static func encodeRLE4(_ rows: [[UInt8]]) -> Data {
        var body = Data()
        for (n, row) in rows.reversed().enumerated() {
            var value = row[0], count = 1
            for px in row.dropFirst() {
                if px == value && count < 255 {
                    count += 1
                } else {
                    body.append(UInt8(count)); body.append(value << 4 | value)
                    value = px; count = 1
                }
            }
            body.append(UInt8(count)); body.append(value << 4 | value)
            if n < rows.count - 1 { body.append(contentsOf: [0, 0]) } // end of line
        }
        body.append(contentsOf: [0, 1]) // end of bitmap

        let headerSize = 54, paletteSize = 16 * 4
        let dataOffset = headerSize + paletteSize
        var bmp = Data()
        bmp.append(contentsOf: [0x42, 0x4D])
        bmp.appendLE(UInt32(dataOffset + body.count))
        bmp.appendLE(UInt32(0))
        bmp.appendLE(UInt32(dataOffset))
        bmp.appendLE(UInt32(40))
        bmp.appendLE(Int32(rows.first?.count ?? width))
        bmp.appendLE(Int32(rows.count))
        bmp.appendLE(UInt16(1))
        bmp.appendLE(UInt16(4))
        bmp.appendLE(UInt32(2)) // BI_RLE4
        bmp.appendLE(UInt32(body.count))
        bmp.appendLE(UInt32(0)); bmp.appendLE(UInt32(0))
        bmp.appendLE(UInt32(16)); bmp.appendLE(UInt32(0))
        for i in 0..<16 {
            let g = UInt8(Int(255.0 / 16.0 * Double(i))) // same palette as Lunii.QT
            bmp.append(contentsOf: [g, g, g, 0])
        }
        bmp.append(body)
        return bmp
    }

    /// Decodes a Lunii RLE4 bitmap back to gray levels (top to bottom). Used for previews and tests.
    /// Decodes a 4-bit RLE bitmap into rows of palette indices (top row first), width × height.
    /// Handles encoded runs, absolute runs (word-aligned), deltas and end-of-line/bitmap markers.
    public static func decodeRLE4(_ data: Data) -> [[UInt8]]? {
        guard data.count > 54, data[data.startIndex] == 0x42, data[data.startIndex + 1] == 0x4D,
              data.uint16LE(at: 28) == 4, data.uint32LE(at: 30) == 2 else { return nil }
        let bytes = [UInt8](data)
        let offset = Int(data.uint32LE(at: 10))
        let w = Int(data.int32LE(at: 18)), h = abs(Int(data.int32LE(at: 22)))
        guard w > 0, h > 0, w <= 4096, h <= 4096, offset < bytes.count else { return nil }
        var grid = [[UInt8]](repeating: [UInt8](repeating: 0, count: w), count: h)
        var x = 0, y = 0  // y counts from the bottom row (BMP order)
        func put(_ v: UInt8) {
            if x < w && y < h { grid[y][x] = v }
            x += 1
        }
        var i = offset
        while i + 1 < bytes.count {
            let a = Int(bytes[i]), b = bytes[i + 1]
            i += 2
            if a > 0 {
                for k in 0..<a { put(k % 2 == 0 ? b >> 4 : b & 0xF) }
            } else if b == 0 {
                x = 0; y += 1
            } else if b == 1 {
                break
            } else if b == 2 {
                guard i + 1 < bytes.count else { break }
                x += Int(bytes[i]); y += Int(bytes[i + 1]); i += 2
            } else {
                let n = Int(b), len = (n + 1) / 2
                guard i + len <= bytes.count else { break }
                for k in 0..<n { let v = bytes[i + k / 2]; put(k % 2 == 0 ? v >> 4 : v & 0xF) }
                i += len + (len % 2)  // absolute runs are padded to a 16-bit boundary
            }
            if y >= h { break }
        }
        return Array(grid.reversed())
    }

    /// Gray level (0–255) of each palette index of a 4-bit bitmap.
    static func paletteGrays(_ data: Data) -> [UInt8] {
        let headerSize = Int(data.uint32LE(at: 14))
        let declared = Int(data.uint32LE(at: 46))
        let count = declared == 0 ? 16 : min(declared, 16)
        let start = 14 + headerSize
        return (0..<16).map { k in
            guard k < count, start + k * 4 + 2 < data.count else { return UInt8(k * 17) }
            let bgr = data.subdata(in: (data.startIndex + start + k * 4)..<(data.startIndex + start + k * 4 + 3))
            let (b, g, r) = (Double(bgr[bgr.startIndex]), Double(bgr[bgr.startIndex + 1]), Double(bgr[bgr.startIndex + 2]))
            return UInt8(max(0, min(255, (0.299 * r + 0.587 * g + 0.114 * b).rounded())))
        }
    }

    /// Renders a Lunii bitmap as a CGImage (for previews).
    public static func cgImage(fromLuniiBitmap data: Data) -> CGImage? {
        guard let rows = decodeRLE4(data), let w = rows.first?.count, w > 0 else { return nil }
        let gray = paletteGrays(data)
        var px = [UInt8]()
        px.reserveCapacity(w * rows.count)
        for r in rows { px.append(contentsOf: r.map { gray[Int($0)] }) }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
