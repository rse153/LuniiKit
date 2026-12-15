import CommonCrypto
import Foundation

/// AES-128-CBC without padding, as used by Lunii v3 devices.
public enum AESCBC {
    public enum Failure: Error { case cryptor(Int32) }

    public static func encrypt(_ data: Data, key: Data, iv: Data) throws -> Data {
        try run(CCOperation(kCCEncrypt), data, key, iv)
    }

    public static func decrypt(_ data: Data, key: Data, iv: Data) throws -> Data {
        try run(CCOperation(kCCDecrypt), data, key, iv)
    }

    private static func run(_ op: CCOperation, _ data: Data, _ key: Data, _ iv: Data) throws -> Data {
        precondition(data.count % kCCBlockSizeAES128 == 0, "AES-CBC data must be block aligned")
        var out = Data(count: data.count)
        var moved = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), 0,
                                keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                inPtr.baseAddress, data.count,
                                outPtr.baseAddress, data.count, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.cryptor(status) }
        return out
    }
}
