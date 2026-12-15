import Foundation

/// A story pack read from any supported format, normalized so that every device writer can install it.
public struct StoryPack: Sendable {
    public enum Format: String, Sendable {
        /// `.plain.pk`: Lunii node files, unencrypted, plus `uuid.bin` and optional metadata.
        case luniiPlain = "Lunii (non chiffré)"
        /// Lunii story directory encrypted with the v1/v2 generic key (most shared packs).
        case luniiEncrypted = "Lunii v2"
        /// Personal backup of a Lunii v3 story (only installable on the same device).
        case luniiV3Backup = "Sauvegarde Lunii v3"
        /// Lunii-format story backed up from a Flam (only installable on the same Flam).
        case luniiFlamBackup = "Sauvegarde Lunii depuis Flam"
        /// STUdio pack: `story.json` + `assets/`.
        case studio = "STUdio"
        /// Flam native story, unencrypted (`.plain.pk` with `.lua` scripts).
        case flamPlain = "Flam (non chiffré)"
        /// Flam native backup (`.lsf` scripts).
        case flamBackup = "Sauvegarde Flam"

        public var isFlamNative: Bool { self == .flamPlain || self == .flamBackup }
        public var isDeviceBound: Bool { self == .luniiV3Backup || self == .luniiFlamBackup || self == .flamBackup }
    }

    public enum Payload: Sendable {
        case file(URL)
        case data(Data)

        func load() throws -> Data {
            switch self {
            case .file(let url): try Data(contentsOf: url)
            case .data(let d): d
            }
        }

        var size: Int64 {
            switch self {
            case .file(let url): Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            case .data(let d): Int64(d.count)
            }
        }
    }

    public enum Transform: Sendable {
        /// Copy as-is.
        case none
        /// Remove the v1/v2 generic XXTEA header encryption first.
        case decryptGenericHeader
        /// Any image → Lunii 4-bit RLE bitmap.
        case image
        /// Any audio → Lunii MP3 (transcoded through ffmpeg when needed, tags stripped).
        case audio(originalName: String)
        /// Flam: whole-file AES with the device key, after decrypting with `from` if given.
        case flamWholeFile(from: LuniiCipher?)
    }

    public struct File: Sendable {
        /// Path relative to the story directory on the device (e.g. `ri`, `rf/000/0000000A`).
        public var path: String
        public var payload: Payload
        public var transform: Transform
        /// Lunii-format story file whose first 512 bytes must be encrypted with the device's story cipher.
        public var encrypt: Bool
    }

    public var format: Format
    public var uuid: UUID
    public var title: String?
    public var description: String?
    public var thumbnail: Data?
    public var nightMode: Bool
    public var files: [File]
    public var source: URL
    /// Temporary extraction directory, deleted when the last copy of this pack goes away.
    var staging: Staging?

    public var estimatedSize: Int64 { files.reduce(0) { $0 + $1.payload.size } }
    public var needsTranscoding: Bool {
        files.contains { f in
            if case .audio(let name) = f.transform, case .file(let url) = f.payload,
               let d = try? Data(contentsOf: url) {
                return AudioConverter.needsTranscoding(fileName: name, data: d)
            }
            return false
        }
    }
}

final class Staging: @unchecked Sendable {
    let url: URL
    init(_ url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Lunii.QT's on-device naming: drop `.plain`/`.mp3`/`.bmp`, upper-case 8+ character file names.
func luniiDevicePath(_ relative: String) -> String {
    var s = relative.replacingOccurrences(of: "\\", with: "/")
    if s.hasSuffix(".plain") { s.removeLast(6) }
    s = s.lowercased()
    for ext in [".mp3", ".bmp"] where s.hasSuffix(ext) { s.removeLast(ext.count) }
    var parts = s.split(separator: "/").map(String.init)
    if let last = parts.last, last.count >= 8 { parts[parts.count - 1] = last.uppercased() }
    return parts.joined(separator: "/")
}

extension StoryPack {
    /// Whether the pack's content can be previewed (not encrypted for another device).
    public var isPreviewable: Bool { !format.isDeviceBound && !format.isFlamNative }

    /// Unencrypted content of a story file, for previews (images in Lunii bitmap format, sounds as provided).
    public func plainData(_ path: String) throws -> Data {
        guard let f = files.first(where: { $0.path == path }) else { throw CocoaError(.fileNoSuchFile) }
        switch f.transform {
        case .none, .audio: return try f.payload.load()
        case .decryptGenericHeader: return LuniiCipher.generic.decryptHeader(try f.payload.load())
        case .image: return try ImageConverter.toLuniiBitmap(try f.payload.load())
        case .flamWholeFile: throw CocoaError(.fileReadCorruptFile)
        }
    }

    public func graph() throws -> StoryGraph {
        try StoryGraph(ni: plainData("ni"), li: plainData("li"), ri: plainData("ri"), si: plainData("si"))
    }
}

extension Storyteller {
    public func graph(of story: DeviceStory) throws -> StoryGraph {
        try StoryGraph(ni: readPlain(story, path: "ni"), li: readPlain(story, path: "li"),
                       ri: readPlain(story, path: "ri"), si: readPlain(story, path: "si"))
    }
}

extension StoryPack {
    /// A readable title from the pack's file name ("3+ Les Artistes.zip" → "Les Artistes").
    public static func title(fromFileName url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if url.pathExtension.lowercased() == "pk", name.hasSuffix(".plain") { name = String(name.dropLast(6)) }
        if let r = name.range(of: #"^\d+\+\s*"#, options: .regularExpression) { name.removeSubrange(r) }
        return name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Title to show: the pack's own, else the catalog's, else the file name.
    public func displayTitle(catalog: StoryCatalog?) -> String {
        title ?? catalog?.info(for: uuid)?.title ?? Self.title(fromFileName: source)
    }
}
