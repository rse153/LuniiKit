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
    /// Only in iCloud for now (not downloaded on this device): identity comes from the shared index.
    public var inCloud: Bool?
    /// Cover of a pack the catalog doesn't know (small image), shared with the other devices.
    public var thumbnail: Data?
    public var id: String { path }

    public init(path: String, size: Int64, modified: Date, identity: PackIdentity? = nil, error: String? = nil) {
        self.path = path
        self.size = size
        self.modified = modified
        self.identity = identity
        self.error = error
    }
}

/// A folder of story packs (on the Mac, or in iCloud Drive shared between devices and people).
///
/// Next to the packs, `index-lunii.json` records what each pack is (identity, cover), so a device
/// where the packs are still only in iCloud can list them without downloading them.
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

    public static let sharedIndexName = "index-lunii.json"
    var sharedIndexFile: URL { folder.appendingPathComponent(Self.sharedIndexName) }

    /// A pack file found in the folder.
    struct Found {
        var path: String
        var url: URL
        var size: Int64
        var modified: Date
        var inCloud: Bool
    }

    /// Lists the packs, including those iCloud hasn't downloaded yet (".Name.zip.icloud" placeholders
    /// or dataless files).
    func listFiles() -> [Found] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .ubiquitousItemDownloadingStatusKey]
        var found: [Found] = []
        // The enumerator may hand back resolved paths (/private/var… for /var…): compare resolved paths.
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.path
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: keys) else { return [] }
        for case let url as URL in e {
            var name = url.lastPathComponent
            var placeholder = false
            if name.hasPrefix(".") {
                guard name.hasSuffix(".icloud") else {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { e.skipDescendants() }
                    continue
                }
                name = String(name.dropFirst().dropLast(".icloud".count))
                placeholder = true
            }
            guard Archive.supportedExtensions.contains((name as NSString).pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let p = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(name).standardizedFileURL.path
            guard p.hasPrefix(base + "/") else { continue }
            let rel = String(p.dropFirst(base.count + 1))
            let real = folder.appendingPathComponent(rel)
            let status = v.ubiquitousItemDownloadingStatus
            let inCloud = placeholder || (status != nil && status != .current && status != .downloaded)
            var size = Int64(v.fileSize ?? 0)
            if placeholder, let d = try? Data(contentsOf: url),
               let plist = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] {
                size = (plist["NSURLFileSizeKey"] as? NSNumber)?.int64Value ?? 0
            }
            found.append(Found(path: rel, url: real, size: size,
                               modified: v.contentModificationDate ?? .distantPast, inCloud: inCloud))
        }
        return found
    }

    /// What the other devices found (`index-lunii.json` in the folder).
    func readSharedIndex() -> [String: LibraryPack] {
        guard let d = try? Data(contentsOf: sharedIndexFile), let items = try? JSONDecoder.backup.decode([LibraryPack].self, from: d) else { return [:] }
        return Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Scans the folder; only new or modified files are opened. Titles/thumbnails go to the catalog.
    /// Packs still in iCloud are not downloaded: they are known through the shared index, else by name.
    @discardableResult
    public func scan(catalog: StoryCatalog?, progress: ProgressHandler? = nil) -> [LibraryPack] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let found = listFiles()
        let shared = readSharedIndex()
        var next: [String: LibraryPack] = [:]
        for (i, f) in found.enumerated() {
            progress?(ProgressEvent(message: f.path, completed: i, total: found.count))
            let sameSize = { (old: LibraryPack) in old.size == f.size || f.size == 0 }
            var item: LibraryPack
            if let old = lock.withLock({ cache[f.path] }), sameSize(old), f.inCloud || abs(old.modified.timeIntervalSince(f.modified)) < 1,
               old.identity == nil || old.identity?.nightMode != nil, old.identity != nil || old.error != nil || f.inCloud {
                item = old
            } else if let known = shared[f.path], known.identity != nil, sameSize(known) {
                item = known
            } else if f.inCloud {
                item = LibraryPack(path: f.path, size: f.size, modified: f.modified)
            } else {
                item = LibraryPack(path: f.path, size: f.size, modified: f.modified)
                do {
                    item.identity = try PackReader.identify(f.url, catalog: catalog)
                } catch {
                    item.error = error.localizedDescription
                }
            }
            if item.thumbnail == nil, let known = shared[f.path], known.identity?.uuid == item.identity?.uuid { item.thumbnail = known.thumbnail }
            // Covers of packs the official catalog doesn't know travel with the index.
            if !f.inCloud, item.thumbnail == nil, let id = item.identity, catalog?.info(for: id.uuid)?.official != true,
               let cover = PackReader.coverImage(f.url), cover.count < 300_000 {
                item.thumbnail = cover
            }
            item.inCloud = f.inCloud ? true : nil
            if !f.inCloud { item.size = f.size; item.modified = f.modified }
            next[f.path] = item
        }
        lock.withLock { cache = next }
        save()
        saveSharedIndex(previous: shared)
        progress?(ProgressEvent(message: "", completed: found.count, total: found.count))
        return items
    }

    /// Updates `index-lunii.json` when this device learnt something (iCloud then syncs it).
    private func saveSharedIndex(previous: [String: LibraryPack]) {
        var merged: [String: LibraryPack] = [:]
        for item in items {
            var entry = item
            entry.inCloud = nil
            if entry.identity == nil, let old = previous[item.path], old.identity != nil { entry = old }
            guard entry.identity != nil else { continue }
            merged[item.path] = entry
        }
        func key(_ d: [String: LibraryPack]) -> [String: String] {
            d.mapValues { "\($0.identity?.uuid.uuidString ?? "")|\($0.size)|\($0.identity?.nightMode.map(String.init) ?? "")|\($0.thumbnail?.count ?? 0)" }
        }
        guard key(merged) != key(previous) else { return }
        let list = merged.values.sorted { $0.path < $1.path }
        guard let d = try? JSONEncoder.backup.encode(list) else { return }
        try? d.write(to: sharedIndexFile, options: .atomic)
    }

    /// The pack's file, downloaded from iCloud first if needed (blocks until it's there).
    public func localURL(of item: LibraryPack, progress: ProgressHandler? = nil) throws -> URL {
        let url = self.url(of: item)
        let fm = FileManager.default
        func ready() -> Bool {
            guard fm.fileExists(atPath: url.path) else { return false }
            let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
            return status == nil || status == .current || status == .downloaded
        }
        if ready() { return url }
        try? fm.startDownloadingUbiquitousItem(at: url)
        // A coordinated read makes the file provider fetch the file.
        var coordError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { _ in
            let start = Date()
            while !ready() {
                if Task.isCancelled { readError = CancellationError(); return }
                if Date().timeIntervalSince(start) > 1800 { break }
                progress?(ProgressEvent(message: "Téléchargement depuis iCloud…", completed: 0, total: 0))
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        if let readError { throw readError }
        if let coordError { throw coordError }
        guard fm.fileExists(atPath: url.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "« \(item.path) » n'a pas pu être téléchargé depuis iCloud."])
        }
        return url
    }

    /// Removes a pack from the folder (and from the index).
    public func remove(_ item: LibraryPack) throws {
        let url = self.url(of: item)
        var removed = false
        #if os(macOS)
        if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil { removed = true }
        #endif
        if !removed {
            var coordError: NSError?
            var removeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordError) { u in
                do { try FileManager.default.removeItem(at: u) } catch { removeError = error }
            }
            if let e = removeError ?? coordError { throw e }
        }
        lock.withLock { _ = cache.removeValue(forKey: item.path) }
        save()
        var shared = readSharedIndex()
        if shared.removeValue(forKey: item.path) != nil,
           let d = try? JSONEncoder.backup.encode(shared.values.sorted { $0.path < $1.path }) {
            try? d.write(to: sharedIndexFile, options: .atomic)
        }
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
