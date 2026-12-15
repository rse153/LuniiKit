import CryptoKit
import Foundation

extension Data {
    /// Reverses the byte order inside every 32-bit word (Lunii key/IV storage format).
    func reversingWords() -> Data {
        precondition(count % 4 == 0)
        var out = Data(capacity: count)
        var i = startIndex
        while i < endIndex {
            out.append(contentsOf: self[i..<(i + 4)].reversed())
            i += 4
        }
        return out
    }

    var hexLower: String { map { String(format: "%02x", $0) }.joined() }
    var hexUpper: String { map { String(format: "%02X", $0) }.joined() }

    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(decoding: chars[i..<(i + 2)], as: UTF8.self), radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        self = out
    }

    func uint16LE(at offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func uint32LE(at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[startIndex + offset + $1]) << (8 * $1) }
    }

    func int32LE(at offset: Int) -> Int32 { Int32(bitPattern: uint32LE(at: offset)) }

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

extension UUID {
    /// The 16 bytes in RFC 4122 order (same as Python's `UUID.bytes`).
    var bytes: Data { Swift.withUnsafeBytes(of: uuid) { Data($0) } }

    init?(bytes: Data) {
        guard bytes.count == 16 else { return nil }
        var t: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &t) { $0.copyBytes(from: bytes) }
        self.init(uuid: t)
    }

    /// Accepts dashed or undashed hexadecimal.
    init?(flexible string: String) {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = UUID(uuidString: s) { self = u; return }
        guard s.count == 32, let d = Data(hex: s), let u = UUID(bytes: d) else { return nil }
        self = u
    }

    /// Last 8 hex digits, uppercased: the story directory name on the device.
    public var shortID: String { String(uuidString.replacingOccurrences(of: "-", with: "").suffix(8)) }
}

extension UUID {
    /// Deterministic RFC 4122 version 5 UUID (SHA-1, URL namespace) for a non-UUID identifier.
    public init(nameBased name: String) {
        let namespace = UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!
        var h = Array(Insecure.SHA1.hash(data: namespace.bytes + Data(name.utf8)).prefix(16))
        h[6] = (h[6] & 0x0F) | 0x50
        h[8] = (h[8] & 0x3F) | 0x80
        self = UUID(bytes: Data(h))!
    }
}
