import Foundation

/// Lunii devices only encrypt the first 512 bytes of each story file.
public enum LuniiCipher: Sendable, Equatable {
    /// Lunii v1/v2: XXTEA (Lunii rounds) with a 16-byte key.
    case xxtea(key: Data)
    /// Lunii v3: AES-128-CBC with key + IV.
    case aes(key: Data, iv: Data)

    public static let headerSize = 512

    /// Generic key burnt into every v1/v2 device; protects story files.
    public static let genericKey: Data = {
        var d = Data()
        for w: UInt32 in [0x91BD_7A0A, 0xA754_40A9, 0xBBD4_9D6C, 0xE0DC_C0E3] { d.appendLE(w) }
        return d
    }()

    public static let generic = LuniiCipher.xxtea(key: genericKey)

    public func encryptHeader(_ data: Data) -> Data {
        switch self {
        case .xxtea(let key):
            let n = Swift.min(Self.headerSize, data.count)
            let n4 = n - n % 4
            guard n4 >= 8 else { return data }
            var out = Data(data)
            out.replaceSubrange(0..<n4, with: XXTEA.encrypt(out.prefix(n4), key: key))
            return out
        case .aes(let key, let iv):
            // Mirrors the reference: files shorter than 512 bytes are zero-padded to 16 and fully encrypted.
            var out = Data(data)
            var n = Swift.min(Self.headerSize, out.count)
            if n % 16 != 0 {
                out.append(Data(count: 16 - out.count % 16))
                n = out.count
            }
            guard n > 0 else { return out }
            // swiftlint:disable:next force_try
            let enc = try! AESCBC.encrypt(out.prefix(n), key: key, iv: iv)
            out.replaceSubrange(0..<n, with: enc)
            return out
        }
    }

    public func decryptHeader(_ data: Data) -> Data {
        var out = Data(data)
        let n = Swift.min(Self.headerSize, out.count)
        switch self {
        case .xxtea(let key):
            let n4 = n - n % 4
            guard n4 >= 8 else { return out }
            out.replaceSubrange(0..<n4, with: XXTEA.decrypt(out.prefix(n4), key: key))
        case .aes(let key, let iv):
            let n16 = n - n % 16
            guard n16 > 0 else { return out }
            // swiftlint:disable:next force_try
            out.replaceSubrange(0..<n16, with: try! AESCBC.decrypt(out.prefix(n16), key: key, iv: iv))
        }
        return out
    }
}
