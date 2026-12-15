import Foundation

/// Corrected Block TEA (XXTEA) as used by Lunii v1/v2 devices.
///
/// Lunii uses a non-standard number of rounds: `1 + 52 / n` instead of `6 + 52 / n`
/// (where `n` is the number of 32-bit words). Words and key are little-endian.
public enum XXTEA {
    private static let delta: UInt32 = 0x9E37_79B9

    /// Number of rounds Lunii uses for a block of `byteCount` bytes.
    public static func luniiRounds(byteCount: Int) -> Int {
        // Python: int(1 + 52 / (len/4)) — float division then truncation.
        let n = Double(byteCount / 4)
        return Int(1.0 + 52.0 / n)
    }

    public static func encrypt(_ data: Data, key: Data, rounds: Int? = nil) -> Data {
        transform(data, key: key, rounds: rounds, encrypt: true)
    }

    public static func decrypt(_ data: Data, key: Data, rounds: Int? = nil) -> Data {
        transform(data, key: key, rounds: rounds, encrypt: false)
    }

    private static func transform(_ data: Data, key: Data, rounds: Int?, encrypt: Bool) -> Data {
        precondition(key.count == 16, "XXTEA key must be 16 bytes")
        precondition(data.count % 4 == 0, "XXTEA data must be a multiple of 4 bytes")
        var v = words(data)
        let k = words(key)
        let n = v.count
        guard n >= 2 else { return data }
        var q = rounds ?? luniiRounds(byteCount: data.count)

        @inline(__always) func mx(_ sum: UInt32, _ y: UInt32, _ z: UInt32, _ p: Int, _ e: UInt32) -> UInt32 {
            (((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))) ^ ((sum ^ y) &+ (k[(p & 3) ^ Int(e)] ^ z))
        }

        if encrypt {
            var sum: UInt32 = 0
            var z = v[n - 1]
            while q > 0 {
                q -= 1
                sum = sum &+ delta
                let e = (sum >> 2) & 3
                for p in 0..<(n - 1) {
                    let y = v[p + 1]
                    v[p] = v[p] &+ mx(sum, y, z, p, e)
                    z = v[p]
                }
                let y = v[0]
                v[n - 1] = v[n - 1] &+ mx(sum, y, z, n - 1, e)
                z = v[n - 1]
            }
        } else {
            var sum = UInt32(truncatingIfNeeded: q) &* delta
            var y = v[0]
            while q > 0 {
                q -= 1
                let e = (sum >> 2) & 3
                for p in stride(from: n - 1, to: 0, by: -1) {
                    let z = v[p - 1]
                    v[p] = v[p] &- mx(sum, y, z, p, e)
                    y = v[p]
                }
                let z = v[n - 1]
                v[0] = v[0] &- mx(sum, y, z, 0, e)
                y = v[0]
                sum = sum &- delta
            }
        }
        return bytes(v)
    }

    private static func words(_ data: Data) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: data.count / 4)
        data.withUnsafeBytes { raw in
            for i in 0..<out.count {
                out[i] = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
            }
        }
        return out
    }

    private static func bytes(_ words: [UInt32]) -> Data {
        var out = Data(capacity: words.count * 4)
        for w in words {
            withUnsafeBytes(of: w.littleEndian) { out.append(contentsOf: $0) }
        }
        return out
    }
}
