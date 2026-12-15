import Foundation

/// Parsed content of the `.mdf` file at the root of a Flam.
public struct FlamMetadata: Sendable {
    public var firmwareMain: String
    public var firmwareComm: String
    public var snu: Data
    public var vid: UInt16
    public var pid: UInt16
    /// Content of the `key` authorization file written in every story directory.
    public var keyFile: Data
    public var storyKey: Data
    public var storyIV: Data

    public var serial: String {
        if snu.allSatisfy({ $0 == 0 }) { return "empty" }
        return String(snu.hexUpper.drop(while: { $0 == "0" }))
    }

    /// Firmware 1.x only accepts native Flam stories.
    public var acceptsLuniiStories: Bool { !firmwareMain.hasPrefix("1.") }

    /// Cipher for Lunii-format stories stored on a Flam (first 512 bytes, word-reversed key/IV).
    public var luniiCipher: LuniiCipher { .aes(key: storyKey.reversingWords(), iv: storyIV.reversingWords()) }

    public static func parse(_ mdf: Data) throws -> FlamMetadata {
        guard mdf.count >= 0x6E else { throw LuniiMetadata.ParseError.truncated }
        let text = String(decoding: mdf.subdata(in: 2..<50), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            .replacingOccurrences(of: "main: ", with: "").replacingOccurrences(of: "comm: ", with: "")
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let main = lines.first.map { String($0.split(separator: "-").first ?? "") } ?? "?.?.?"
        let comm = lines.count > 1 ? String(lines[1].split(separator: "-").first ?? "") : "?.?.?"
        let snuText = String(decoding: mdf.subdata(in: 0x32..<0x4A), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
        guard let snu = Data(hex: snuText) else { throw LuniiMetadata.ParseError.truncated }
        let hex = Data(snu.hexLower.utf8)
        let material = mdf.subdata(in: 0x4E..<0x6E)
        let keyFile: Data, key: Data, iv: Data
        if main.hasPrefix("1.") {
            keyFile = material
            key = hex + Data([0, 0])
            iv = Data(count: 8) + hex.prefix(8)
        } else {
            keyFile = hex + Data(count: 10) + hex.prefix(8)
            key = material.prefix(16)
            iv = material.suffix(16)
        }
        return FlamMetadata(firmwareMain: main, firmwareComm: comm, snu: snu,
                            vid: mdf.uint16LE(at: 0x4A), pid: mdf.uint16LE(at: 0x4C),
                            keyFile: keyFile, storyKey: Data(key), storyIV: Data(iv))
    }

    /// Whole-file AES (zero padded), used for Flam scripts and `info`.
    static func encryptWhole(_ data: Data, key: Data, iv: Data) throws -> Data {
        var d = data
        if d.count % 16 != 0 { d.append(Data(count: 16 - d.count % 16)) }
        return d.isEmpty ? d : try AESCBC.encrypt(d, key: key, iv: iv)
    }

    static func decryptWhole(_ data: Data, key: Data, iv: Data) throws -> Data {
        let n = data.count - data.count % 16
        return n == 0 ? data : try AESCBC.decrypt(data.prefix(n), key: key, iv: iv)
    }
}
