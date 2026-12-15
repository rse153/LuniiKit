import Foundation

/// Where the app keeps its own files.
public struct AppPaths: Sendable {
    public var root: URL

    public init(root: URL) { self.root = root }

    /// `~/Library/Application Support/Lunii`, or `$LUNII_HOME` when set (tests, portable use).
    public static var standard: AppPaths {
        if let env = ProcessInfo.processInfo.environment["LUNII_HOME"], !env.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: env, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppPaths(root: base.appendingPathComponent("Lunii", isDirectory: true))
    }

    /// Lunii.QT's directory, read for compatibility (keys, metadata backups, third-party DB).
    public static var legacyLuniiQt: URL {
        userHome.appendingPathComponent(".lunii-qt", isDirectory: true)
    }

    /// The user's home directory (the app container's on iOS).
    static var userHome: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
        #else
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        #endif
    }

    public var keys: URL { root.appendingPathComponent("keys", isDirectory: true) }
    public var cache: URL { root.appendingPathComponent("cache", isDirectory: true) }
    public var thumbnails: URL { cache.appendingPathComponent("thumbnails", isDirectory: true) }
    public var officialDB: URL { root.appendingPathComponent("official.json") }
    public var thirdPartyDB: URL { root.appendingPathComponent("third-party.json") }
    public var firmware: URL { root.appendingPathComponent("firmware", isDirectory: true) }
    public var creations: URL { root.appendingPathComponent("creations", isDirectory: true) }

    func ensure(_ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}

/// Device keys and `.md` backups for Lunii v3 (and Flam).
public struct KeyStore: Sendable {
    public var paths: AppPaths
    public var legacy: URL?

    public init(paths: AppPaths = .standard, legacy: URL? = AppPaths.legacyLuniiQt) {
        self.paths = paths
        self.legacy = legacy
    }

    private func candidates(_ name: String) -> [URL] {
        [paths.keys.appendingPathComponent(name)] + (legacy.map { [$0.appendingPathComponent(name)] } ?? [])
    }

    private func firstExisting(_ name: String) -> Data? {
        candidates(name).lazy.compactMap { try? Data(contentsOf: $0) }.first
    }

    /// Real device key + IV (`<serial>.keys`: 16 bytes key, 16 bytes IV, word-reversed).
    public func deviceKeys(serial: String) -> (Data, Data)? {
        guard let d = firstExisting("\(serial).keys"), d.count >= 32 else { return nil }
        return (d.prefix(16).reversingWords(), d.subdata(in: 16..<32).reversingWords())
    }

    public func importDeviceKeys(from file: URL, serial: String) throws {
        let d = try Data(contentsOf: file)
        guard d.count >= 32 else { throw CocoaError(.fileReadCorruptFile) }
        paths.ensure(paths.keys)
        try d.prefix(32).write(to: paths.keys.appendingPathComponent("\(serial).keys"), options: .atomic)
    }

    public func metadataBackup(serial: String, version: Int) -> Data? {
        firstExisting("\(serial).v\(version).md")
    }

    /// Keeps a copy of a v3 `.md`: a firmware update can replace it and the copy holds the story keys.
    public func backupMetadataIfNeeded(_ md: Data, serial: String, version: Int) {
        let url = paths.keys.appendingPathComponent("\(serial).v\(version).md")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        paths.ensure(paths.keys)
        try? md.write(to: url, options: .atomic)
    }
}
