import Foundation

public enum DeviceModel: String, Sendable, Codable {
    case luniiV1 = "Lunii v1"
    case luniiV2 = "Lunii v2"
    case luniiV1or2 = "Lunii v1/v2"
    case luniiV3 = "Lunii v3"
    case flam = "Flam"

    public var usesXXTEA: Bool { self == .luniiV1 || self == .luniiV2 || self == .luniiV1or2 }
}

public enum USBID {
    public static let luniiV1 = (vid: UInt16(0x0C45), pid: UInt16(0x6820))
    public static let luniiV1Fw2 = (vid: UInt16(0x0C45), pid: UInt16(0x6840))
    public static let luniiV2V3 = (vid: UInt16(0x0483), pid: UInt16(0xA341))
    public static let flam = (vid: UInt16(0x303A), pid: UInt16(0x819E))
}

/// Parsed content of the `.md` file at the root of a Lunii SD card.
public struct LuniiMetadata: Sendable {
    public var mdVersion: Int
    public var model: DeviceModel
    public var firmware: String
    /// Raw serial number bytes (8 for v1/v2, 7 for v3).
    public var snu: Data
    public var vid: UInt16
    public var pid: UInt16

    /// v1/v2: per-device XXTEA key (used for the `bt` authorization file).
    public var deviceKey: Data?
    /// v3: AES story key/IV derived from the metadata (or from real device keys).
    public var storyKey: Data?
    public var storyIV: Data?
    /// v3: real device key/IV, only known if the user provided them.
    public var deviceIV: Data?
    /// v3: authorization file written in every story directory.
    public var bt: Data?
    /// True when the `.md` format was not recognized and a backup was used.
    public var recoveredFromBackup = false

    /// Serial number as shown to users (hex, uppercase, leading zeros stripped).
    public var serial: String {
        if snu.allSatisfy({ $0 == 0 }) { return "empty" }
        let s = snu.hexUpper.drop(while: { $0 == "0" })
        return String(s)
    }

    public var canInstall: Bool {
        model.usesXXTEA ? deviceKey != nil : (storyKey != nil && storyIV != nil && bt != nil)
    }

    /// Cipher protecting story files on this device.
    public var storyCipher: LuniiCipher? {
        if model.usesXXTEA { return .generic }
        guard let k = storyKey, let iv = storyIV else { return nil }
        return .aes(key: k, iv: iv)
    }

    public enum ParseError: Error, LocalizedError {
        case missing, truncated
        public var errorDescription: String? {
            switch self {
            case .missing: "Fichier .md introuvable : ce volume n'est pas une Lunii."
            case .truncated: "Fichier .md tronqué ou corrompu."
            }
        }
    }

    /// Parses a `.md` file. `keys` gives access to user-provided v3 keys and metadata backups.
    public static func parse(_ md: Data, keys: KeyStore?) throws -> LuniiMetadata {
        guard md.count >= 2 else { throw ParseError.truncated }
        let version = Int(md.uint16LE(at: 0))
        if (1...5).contains(version), md.count == 512 {
            return parseV1to5(md, version: version)
        }
        if (6...7).contains(version), md.count == 112 || md.count == 128 {
            var meta = try parseV3Header(md, version: version)
            if let keys { keys.backupMetadataIfNeeded(md, serial: meta.serial, version: version) }
            applyV3StoryKeys(from: md, version: version, to: &meta)
            meta.loadRealV3Keys(keys)
            return meta
        }
        return try parseUnsupported(md, keys: keys)
    }

    // MARK: v1 / v2

    private static func parseV1to5(_ md: Data, version: Int) -> LuniiMetadata {
        let major = md.uint16LE(at: 6), minor = md.uint16LE(at: 8)
        let snu = md.subdata(in: 10..<18)
        let vid = md.uint16LE(at: 18), pid = md.uint16LE(at: 20)
        let model: DeviceModel
        switch (vid, pid) {
        case (USBID.luniiV1.vid, USBID.luniiV1.pid), (USBID.luniiV1Fw2.vid, USBID.luniiV1Fw2.pid): model = .luniiV1
        case (USBID.luniiV2V3.vid, USBID.luniiV2V3.pid): model = .luniiV2
        default: model = .luniiV1or2
        }
        let raw = md.subdata(in: 0x100..<0x200)
        let dec = XXTEA.decrypt(raw, key: LuniiCipher.genericKey)
        let deviceKey = dec.subdata(in: 8..<16) + dec.subdata(in: 0..<8)
        return LuniiMetadata(mdVersion: version, model: model, firmware: "\(major).\(minor)",
                             snu: snu, vid: vid, pid: pid, deviceKey: deviceKey)
    }

    // MARK: v3

    private static func parseV3Header(_ md: Data, version: Int) throws -> LuniiMetadata {
        guard md.count >= 0x60 else { throw ParseError.truncated }
        let digit = { (i: Int) in Int(md[i]) - 0x30 }
        let fw = "\(digit(2)).\(digit(4)).\(digit(6))"
        let snuASCII = String(decoding: md.subdata(in: 0x1A..<0x28), as: UTF8.self)
        guard let snu = Data(hex: snuASCII) else { throw ParseError.truncated }
        return LuniiMetadata(mdVersion: version, model: .luniiV3, firmware: fw, snu: snu,
                             vid: USBID.luniiV2V3.vid, pid: USBID.luniiV2V3.pid)
    }

    /// The "fake" story keys derived from the serial number (works on firmware 3.x, see Lunii.QT).
    static func serialStoryKeys(snu: Data) -> (key: Data, iv: Data) {
        let hex = Data(snu.hexLower.utf8)
        let key = (hex + Data([0, 0])).reversingWords()
        let iv = (Data(count: 8) + hex.prefix(8)).reversingWords()
        return (key, iv)
    }

    private static func applyV3StoryKeys(from md: Data, version: Int, to meta: inout LuniiMetadata) {
        if version == 6 {
            meta.bt = md.subdata(in: 0x40..<0x60)
            (meta.storyKey, meta.storyIV) = serialStoryKeys(snu: meta.snu)
        } else {
            meta.storyKey = md.subdata(in: 0x40..<0x50).reversingWords()
            meta.storyIV = md.subdata(in: 0x50..<0x60).reversingWords()
            let hex = Data(meta.snu.hexLower.utf8)
            meta.bt = hex + Data(count: 10) + hex.prefix(8)
        }
    }

    private mutating func loadRealV3Keys(_ keys: KeyStore?) {
        guard let (key, iv) = keys?.deviceKeys(serial: serial) else { return }
        deviceKey = key
        deviceIV = iv
    }

    private static func parseUnsupported(_ md: Data, keys: KeyStore?) throws -> LuniiMetadata {
        guard md.count >= 0x28 else { throw ParseError.truncated }
        let digit = { (i: Int) in Int(md[i]) & ~0x30 }
        let fw = "\(digit(2)).\(digit(4)).\(digit(6))"
        let snu = Data(hex: String(decoding: md.subdata(in: 0x1A..<0x28), as: UTF8.self)) ?? Data(count: 16)
        var meta = LuniiMetadata(mdVersion: Int(md[0]), model: .luniiV3, firmware: fw, snu: snu,
                                 vid: USBID.luniiV2V3.vid, pid: USBID.luniiV2V3.pid)
        meta.recoveredFromBackup = true
        for v in [6, 7] where meta.storyKey == nil {
            if let backup = keys?.metadataBackup(serial: meta.serial, version: v),
               backup.count >= 0x60, Int(backup.uint16LE(at: 0)) == v,
               Data(hex: String(decoding: backup.subdata(in: 0x1A..<0x28), as: UTF8.self)) == snu {
                applyV3StoryKeys(from: backup, version: v, to: &meta)
            }
        }
        meta.loadRealV3Keys(keys)
        if let dk = meta.deviceKey, let div = meta.deviceIV {
            let (k, iv) = serialStoryKeys(snu: snu)
            meta.storyKey = k
            meta.storyIV = iv
            meta.bt = try? AESCBC.encrypt(k.reversingWords() + iv.reversingWords(), key: dk, iv: div)
        }
        return meta
    }

    /// v3: keys protecting a given story, from its `bt` file when real device keys are known.
    public func v3StoryCipher(bt: Data?) -> LuniiCipher? {
        if let bt, bt.count >= 0x20, let dk = deviceKey, let div = deviceIV,
           let plain = try? AESCBC.decrypt(bt.prefix(0x20), key: dk, iv: div) {
            return .aes(key: plain.prefix(16).reversingWords(), iv: plain.subdata(in: 16..<32).reversingWords())
        }
        let (k, iv) = LuniiMetadata.serialStoryKeys(snu: snu)
        return .aes(key: k, iv: iv)
    }
}
