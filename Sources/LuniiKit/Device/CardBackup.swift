import Foundation

/// A full copy of a card, kept on the Mac. Unchanged files are hard-linked to the previous backup,
/// so each new backup only costs the space of what changed.
public struct CardBackup: Identifiable, Sendable, Codable {
    public var url: URL
    public var date: Date
    public var serial: String
    public var model: String
    public var firmware: String
    public var storyCount: Int
    public var id: URL { url }

    /// Opens the backup as a (read-only) device, to list or extract its stories.
    public func open(keys: KeyStore = KeyStore()) throws -> Storyteller { try Storyteller(root: url, keys: keys) }
}

public enum CardBackups {
    static let infoFile = "lunii-backup.json"
    static let skipped: Set<String> = [".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", ".DS_Store", ".metadata_never_index"]

    public static func folder(_ paths: AppPaths = .standard) -> URL { paths.root.appendingPathComponent("backups", isDirectory: true) }

    public static func list(serial: String? = nil, paths: AppPaths = .standard) -> [CardBackup] {
        let fm = FileManager.default
        let base = folder(paths)
        let serials = serial.map { [$0] } ?? ((try? fm.contentsOfDirectory(atPath: base.path)) ?? [])
        var out: [CardBackup] = []
        for s in serials {
            let dir = base.appendingPathComponent(s)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !name.hasPrefix(".") {
                let url = dir.appendingPathComponent(name, isDirectory: true)
                guard let d = try? Data(contentsOf: url.appendingPathComponent(infoFile)),
                      var b = try? JSONDecoder.backup.decode(CardBackup.self, from: d) else { continue }
                b.url = url
                out.append(b)
            }
        }
        return out.sorted { $0.date > $1.date }
    }

    static func shouldCopy(_ name: String) -> Bool {
        !skipped.contains(name) && !name.hasPrefix("._") && !name.hasPrefix(".tmp-")
    }

    /// Relative paths of every file worth saving on the card.
    static func files(in root: URL) -> [String] {
        let fm = FileManager.default
        let base = root.standardizedFileURL.path
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [String] = []
        for case let url as URL in e {
            guard shouldCopy(url.lastPathComponent) else { e.skipDescendants(); continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let p = url.standardizedFileURL.path
            if p.hasPrefix(base + "/") { out.append(String(p.dropFirst(base.count + 1))) }
        }
        return out.sorted()
    }

    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let x = try? a.resourceValues(forKeys: keys), let y = try? b.resourceValues(forKeys: keys),
              let dx = x.contentModificationDate, let dy = y.contentModificationDate else { return false }
        return x.fileSize == y.fileSize && abs(dx.timeIntervalSince(dy)) < 2.5
    }

    /// Backs up the whole card. Keeps the `keep` most recent backups of this device.
    @discardableResult
    public static func create(_ device: Storyteller, paths: AppPaths = .standard, keep: Int = 5,
                              progress: ProgressHandler? = nil) throws -> CardBackup {
        let fm = FileManager.default
        let dir = folder(paths).appendingPathComponent(device.serial, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let previous = list(serial: device.serial, paths: paths).first
        let stamp = DateFormatter.backupName.string(from: Date())
        let tmp = dir.appendingPathComponent(".inprogress-\(stamp)", isDirectory: true)
        try? fm.removeItem(at: tmp)
        var done = false
        defer { if !done { try? fm.removeItem(at: tmp) } }

        let files = files(in: device.root)
        for (i, rel) in files.enumerated() {
            try Task.checkCancellation()
            progress?(ProgressEvent(message: rel, completed: i, total: files.count))
            let src = device.root.appendingPathComponent(rel), dst = tmp.appendingPathComponent(rel)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let prev = previous?.url.appendingPathComponent(rel), sameFile(src, prev), (try? fm.linkItem(at: prev, to: dst)) != nil {
                continue
            }
            try fm.copyItem(at: src, to: dst)
        }
        var backup = CardBackup(url: dir.appendingPathComponent(stamp, isDirectory: true), date: Date(), serial: device.serial,
                                model: device.modelName, firmware: device.firmware, storyCount: device.stories.count)
        try JSONEncoder.backup.encode(backup).write(to: tmp.appendingPathComponent(infoFile))
        try fm.moveItem(at: tmp, to: backup.url)
        done = true
        progress?(ProgressEvent(message: "Sauvegarde terminée", completed: files.count, total: files.count))
        for old in list(serial: device.serial, paths: paths).dropFirst(max(1, keep)) { try? fm.removeItem(at: old.url) }
        backup.url = backup.url.standardizedFileURL
        return backup
    }

    /// Paths a restore is allowed to change: stories, indexes and settings (never the firmware's own files).
    static func isRestorable(_ rel: String) -> Bool {
        let top = rel.split(separator: "/").first.map(String.init) ?? rel
        return [".content", ".content.hidden", "str", "str.hidden"].contains(top)
            || [".pi", ".pi.hidden", ".cfg", "etc/library/list", "etc/library/list.hidden"].contains(rel)
    }

    /// Puts the card back exactly as it was in `backup` (same device only).
    public static func restore(_ backup: CardBackup, to device: Storyteller, progress: ProgressHandler? = nil) throws {
        guard backup.serial == device.serial else {
            throw StorytellerError.incompatible("Cette sauvegarde vient d'un autre appareil (n° \(backup.serial)) : utilise « Transférer les histoires ».")
        }
        let fm = FileManager.default
        let wanted = files(in: backup.url).filter(isRestorable)
        let wantedSet = Set(wanted)
        // Remove story files that did not exist at backup time.
        for rel in files(in: device.root).filter(isRestorable) where !wantedSet.contains(rel) {
            try fm.removeItem(at: device.root.appendingPathComponent(rel))
        }
        for (i, rel) in wanted.enumerated() {
            try Task.checkCancellation()
            progress?(ProgressEvent(message: rel, completed: i, total: wanted.count))
            let src = backup.url.appendingPathComponent(rel), dst = device.root.appendingPathComponent(rel)
            if fm.fileExists(atPath: dst.path) {
                if sameFile(src, dst) { continue }
                try fm.removeItem(at: dst)
            }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: dst)
        }
        removeEmptyDirectories(in: device.root)
        try? fm.removeItem(at: device.root.appendingPathComponent("usr/0/library.cache"))
        try device.reload()
        progress?(ProgressEvent(message: "Restauration terminée", completed: wanted.count, total: wanted.count))
    }

    static func removeEmptyDirectories(in root: URL) {
        let fm = FileManager.default
        for top in [".content", ".content.hidden", "str", "str.hidden"] {
            let base = root.appendingPathComponent(top)
            guard let e = fm.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            let dirs = e.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            for d in dirs.sorted(by: { $0.path.count > $1.path.count }) where ((try? fm.contentsOfDirectory(atPath: d.path)) ?? ["x"]).isEmpty {
                try? fm.removeItem(at: d)
            }
        }
    }

    public struct TransferReport: Sendable {
        public var installed: [UUID] = []
        public var skippedOfficial: [UUID] = []
        public var alreadyThere: [UUID] = []
        public var failed: [(UUID, String)] = []
    }

    /// Reinstalls the stories of a backup onto another device (non-official stories only:
    /// official ones are downloaded again from the Luniistore).
    public static func transfer(_ backup: CardBackup, to device: Storyteller, catalog: StoryCatalog,
                                options: InstallOptions = InstallOptions(), keys: KeyStore = KeyStore(),
                                progress: ProgressHandler? = nil) throws -> TransferReport {
        let source = try backup.open(keys: keys)
        var report = TransferReport()
        for (i, s) in source.stories.enumerated() {
            try Task.checkCancellation()
            progress?(ProgressEvent(message: catalog.info(for: s.uuid)?.title ?? s.uuid.shortID, completed: i, total: source.stories.count))
            if device.stories.contains(where: { $0.uuid == s.uuid }) { report.alreadyThere.append(s.uuid); continue }
            if catalog.isOfficial(s.uuid) { report.skippedOfficial.append(s.uuid); continue }
            do {
                try device.install(try source.plainPack(of: s, catalog: catalog), catalog: catalog, options: options)
                if s.hidden { try device.setHidden([s.uuid], hidden: true) }
                report.installed.append(s.uuid)
            } catch {
                report.failed.append((s.uuid, error.localizedDescription))
            }
        }
        return report
    }

    public static func delete(_ backup: CardBackup) throws { try FileManager.default.removeItem(at: backup.url) }

    /// Bytes used by a backup (hard-linked files shared with other backups are counted once per backup).
    public static func size(_ backup: CardBackup) -> Int64 { Storyteller.directorySize(backup.url) }
}

extension DateFormatter {
    static let backupName: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f
    }()
}

extension JSONEncoder {
    static let backup: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .prettyPrinted; return e }()
}

extension JSONDecoder {
    static let backup: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
