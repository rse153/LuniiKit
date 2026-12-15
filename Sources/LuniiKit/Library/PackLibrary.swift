import Foundation

/// What a pack file contains, found without installing it.
public struct PackIdentity: Codable, Sendable, Hashable {
    public var uuid: UUID
    public var format: String
    public var title: String?
    /// Whether the story supports the device's night mode (nil: unknown, from an older index).
    public var nightMode: Bool?

    public init(uuid: UUID, format: String, title: String?, nightMode: Bool? = nil) {
        self.uuid = uuid
        self.format = format
        self.title = title
        self.nightMode = nightMode
    }
}

public struct LibraryPack: Codable, Identifiable, Sendable, Hashable {
    /// Path relative to the library folder.
    public var path: String
    public var size: Int64
    public var modified: Date
    public var identity: PackIdentity?
    public var error: String?
    public var id: String { path }
}

/// A folder of story packs on the Mac.
public final class PackLibrary: @unchecked Sendable {
    public let folder: URL
    let indexFile: URL
    private let lock = NSLock()
    private var cache: [String: LibraryPack] = [:]

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Lunii", isDirectory: true)
    }

    public init(folder: URL = PackLibrary.defaultFolder, paths: AppPaths = .standard) {
        self.folder = folder
        indexFile = paths.cache.appendingPathComponent("library-index.json")
        if let d = try? Data(contentsOf: indexFile), let items = try? JSONDecoder.backup.decode([LibraryPack].self, from: d) {
            cache = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    public var items: [LibraryPack] { lock.withLock { cache.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } } }

    public func item(for uuid: UUID) -> LibraryPack? { lock.withLock { cache.values.first { $0.identity?.uuid == uuid } } }

    public var uuids: Set<UUID> { lock.withLock { Set(cache.values.compactMap { $0.identity?.uuid }) } }

    public func url(of item: LibraryPack) -> URL { folder.appendingPathComponent(item.path) }

    /// Scans the folder; only new or modified files are opened. Titles/thumbnails go to the catalog.
    @discardableResult
    public func scan(catalog: StoryCatalog?, progress: ProgressHandler? = nil) -> [LibraryPack] {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var found: [(String, URL, Int64, Date)] = []
        let base = folder.standardizedFileURL.path
        if let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in e where Archive.supportedExtensions.contains(url.pathExtension.lowercased()) {
                guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
                let p = url.standardizedFileURL.path
                guard p.hasPrefix(base + "/") else { continue }
                found.append((String(p.dropFirst(base.count + 1)), url, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast))
            }
        }
        var next: [String: LibraryPack] = [:]
        for (i, (rel, url, size, date)) in found.enumerated() {
            progress?(ProgressEvent(message: rel, completed: i, total: found.count))
            if let old = lock.withLock({ cache[rel] }), old.size == size, abs(old.modified.timeIntervalSince(date)) < 1,
               old.identity == nil || old.identity?.nightMode != nil {
                next[rel] = old
                continue
            }
            var item = LibraryPack(path: rel, size: size, modified: date)
            do {
                item.identity = try PackReader.identify(url, catalog: catalog)
            } catch {
                item.error = error.localizedDescription
            }
            next[rel] = item
        }
        lock.withLock { cache = next }
        save()
        progress?(ProgressEvent(message: "", completed: found.count, total: found.count))
        return items
    }

    private func save() {
        try? FileManager.default.createDirectory(at: indexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder.backup.encode(items) { try? d.write(to: indexFile, options: .atomic) }
    }

    /// Copies a pack into the library (unless the same story is already there). Returns the new item.
    @discardableResult
    public func add(_ url: URL, identity: PackIdentity? = nil, catalog: StoryCatalog?) throws -> LibraryPack? {
        let fm = FileManager.default
        let id = try identity ?? PackReader.identify(url, catalog: catalog)
        if item(for: id.uuid) != nil { return nil }
        if url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") { scan(catalog: catalog); return item(for: id.uuid) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var dest = folder.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(n).\(url.pathExtension)")
            n += 1
        }
        try fm.copyItem(at: url, to: dest)
        let v = try dest.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let item = LibraryPack(path: dest.lastPathComponent, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate ?? Date(), identity: id)
        lock.withLock { cache[item.path] = item }
        save()
        return item
    }
}

extension PackReader {
    /// Finds a pack's story UUID and title cheaply: only small files are read from the archive.
    public static func identify(_ url: URL, catalog: StoryCatalog? = nil) throws -> PackIdentity {
        var id = try identifyCore(url, catalog: catalog)
        if id.title?.isEmpty ?? true {
            id.title = StoryPack.title(fromFileName: url)
            catalog?.addThirdParty(uuid: id.uuid, title: id.title, description: nil, thumbnail: nil)
        }
        return id
    }

    static func identifyCore(_ url: URL, catalog: StoryCatalog?) throws -> PackIdentity {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if !isDir.boolValue, let names = try? Archive.list(url) {
            func first(_ base: String) -> String? { names.first { ($0 as NSString).lastPathComponent == base } }
            if let json = first("story.json"), let data = try? Archive.read(url, entry: json),
               let story = try? StudioStory(json: data) {
                if let thumb = first("thumbnail.png"), let t = try? Archive.read(url, entry: thumb) { catalog?.storeThumbnailIfMissing(t, for: story.uuid) }
                let title = story.title.isEmpty ? catalog?.info(for: story.uuid)?.title : story.title
                if !story.title.isEmpty, catalog?.isOfficial(story.uuid) != true {
                    catalog?.addThirdParty(uuid: story.uuid, title: story.title, description: story.description, thumbnail: nil)
                }
                return PackIdentity(uuid: story.uuid, format: StoryPack.Format.studio.rawValue, title: title, nightMode: story.nightMode)
            }
            if let bin = first("uuid.bin"), let data = try? Archive.read(url, entry: bin), let id = UUID(bytes: data.prefix(16)) {
                var title: String?
                if let meta = first("_metadata.json"), let d = try? Archive.read(url, entry: meta),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    title = obj["title"] as? String
                    catalog?.addThirdParty(uuid: id, title: title, description: obj["description"] as? String, thumbnail: nil)
                }
                if let thumb = first("_thumbnail.png"), let t = try? Archive.read(url, entry: thumb) { catalog?.storeThumbnailIfMissing(t, for: id) }
                let fmt = names.contains { $0.hasSuffix(".lua") } ? StoryPack.Format.flamPlain : .luniiPlain
                return PackIdentity(uuid: id, format: fmt.rawValue, title: title ?? catalog?.info(for: id)?.title,
                                    nightMode: names.contains { ($0 as NSString).lastPathComponent == "nm" })
            }
            // Encrypted story directory: the folder carries the UUID.
            if let ni = names.first(where: { ($0 as NSString).lastPathComponent == "ni" }) {
                let dir = ((ni as NSString).deletingLastPathComponent as NSString).lastPathComponent
                if let id = UUID(flexible: dir) {
                    return PackIdentity(uuid: id, format: StoryPack.Format.luniiEncrypted.rawValue, title: catalog?.info(for: id)?.title,
                                        nightMode: names.contains { ($0 as NSString).lastPathComponent == "nm" })
                }
            }
        }
        let pack = try open(url)
        return PackIdentity(uuid: pack.uuid, format: pack.format.rawValue, title: pack.title ?? catalog?.info(for: pack.uuid)?.title,
                            nightMode: pack.nightMode)
    }
}

extension PackReader {
    /// A cover for a pack, read from the archive without extracting it: `thumbnail.png`/`_thumbnail.png`,
    /// else the image of a STUdio pack's first screen. Image data in any ImageIO format (PNG, BMP…).
    public static func coverImage(_ url: URL) -> Data? {
        guard let names = try? Archive.list(url) else { return nil }
        func first(_ base: String) -> String? { names.first { ($0 as NSString).lastPathComponent == base } }
        for t in ["thumbnail.png", "_thumbnail.png"] {
            if let e = first(t), let d = try? Archive.read(url, entry: e), !d.isEmpty { return d }
        }
        guard let json = first("story.json"), let d = try? Archive.read(url, entry: json),
              let root = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let stages = root["stageNodes"] as? [[String: Any]] else { return nil }
        let entry = stages.first { $0["squareOne"] as? Bool == true } ?? stages.first
        guard let image = entry?["image"] as? String else { return nil }
        let dir = (json as NSString).deletingLastPathComponent
        let path = dir.isEmpty ? "assets/\(image)" : "\(dir)/assets/\(image)"
        return try? Archive.read(url, entry: path)
    }
}
