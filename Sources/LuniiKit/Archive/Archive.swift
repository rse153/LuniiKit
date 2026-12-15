import Foundation

/// Low-level archive access. On macOS the default is `BSDTarArchiveBackend` (the system's bsdtar);
/// elsewhere (iOS) `SwiftArchiveBackend` (zip, 7z, tar). Replaceable through `Archive.backend`.
public protocol ArchiveBackend: Sendable {
    /// Extracts every entry of `archive` into `dest` (an existing, empty directory).
    /// Entries must never land outside `dest`: use `Archive.destination(of:in:)` to resolve their paths.
    func extract(_ archive: URL, into dest: URL) throws
    /// Entry names of an archive (directories may be included, ending with "/").
    func list(_ archive: URL) throws -> [String]
    /// Content of one entry.
    func read(_ archive: URL, entry: String) throws -> Data
    /// Creates a zip at `output` (which does not exist) from `entries`, paths relative to `base`
    /// (a directory entry is added recursively).
    func createZip(at output: URL, from base: URL, entries: [String]) throws
}

/// Archive handling. Security checks (symlink removal, password detection) live here so that every
/// backend inherits them.
public enum Archive {
    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    /// The backend used by every function below. Set it once, at launch, before any archive work.
    #if os(macOS)
    nonisolated(unsafe) public static var backend: any ArchiveBackend = BSDTarArchiveBackend()
    #else
    nonisolated(unsafe) public static var backend: any ArchiveBackend = SwiftArchiveBackend()
    #endif

    /// Extensions accepted as story packs.
    public static let supportedExtensions = ["zip", "7z", "pk", "rar", "tar", "tgz", "gz", "xz", "bz2"]

    public static func isSupported(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return true }
        return supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Extracts `archive` into a new temporary directory and returns it. The caller removes it.
    public static func extract(_ archive: URL) throws -> URL {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("lunii-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        do {
            try backend.extract(archive, into: dest)
            try removeEscapingLinks(in: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            if let f = error as? Failure, f.errorDescription?.contains("passphrase") == true {
                throw Failure(errorDescription: "Archive protégée par mot de passe : non prise en charge.")
            }
            throw error
        }
        return dest
    }

    /// Entry names of an archive.
    public static func list(_ archive: URL) throws -> [String] {
        try backend.list(archive).filter { !$0.hasSuffix("/") }
    }

    /// Content of one (small) entry, without extracting the rest.
    public static func read(_ archive: URL, entry: String) throws -> Data {
        try backend.read(archive, entry: entry)
    }

    /// Creates a zip of `entries` (paths relative to `base`).
    public static func createZip(at output: URL, from base: URL, entries: [String]) throws {
        try? FileManager.default.removeItem(at: output)
        try backend.createZip(at: output, from: base, entries: entries)
    }

    /// Where an entry named `entry` goes inside `dest`; refuses absolute paths and ".." components (zip-slip).
    public static func destination(of entry: String, in dest: URL) throws -> URL {
        let parts = entry.split(separator: "/", omittingEmptySubsequences: true)
        guard !entry.hasPrefix("/"), !entry.contains("\\"), !parts.contains(where: { $0 == ".." }) else {
            throw Failure(errorDescription: "Archive illisible : chemin interdit « \(entry) »")
        }
        return parts.reduce(dest) { $0.appendingPathComponent(String($1)) }
    }

    /// Symlinks from an untrusted archive could point outside the staging directory: drop them all.
    private static func removeEscapingLinks(in dir: URL) throws {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            try fm.removeItem(at: url)
        }
    }
}

/// Placeholder for platforms without an archive backend yet.
public struct UnavailableArchiveBackend: ArchiveBackend {
    public init() {}
    private var failure: Archive.Failure {
        Archive.Failure(errorDescription: "La lecture et la création d'archives ne sont pas encore disponibles sur iPhone.")
    }
    public func extract(_ archive: URL, into dest: URL) throws { throw failure }
    public func list(_ archive: URL) throws -> [String] { throw failure }
    public func read(_ archive: URL, entry: String) throws -> Data { throw failure }
    public func createZip(at output: URL, from base: URL, entries: [String]) throws { throw failure }
}

#if os(macOS)
/// macOS's built-in `bsdtar` (libarchive): reads zip, 7z (LZMA/LZMA2/PPMd/BCJ2), rar, tar.*
/// without any third-party dependency.
public struct BSDTarArchiveBackend: ArchiveBackend {
    static let bsdtar = URL(fileURLWithPath: "/usr/bin/tar")

    public init() {}

    public func extract(_ archive: URL, into dest: URL) throws {
        // bsdtar refuses absolute paths and ".." components by default (no -P).
        let args = ["-x", "-f", archive.path, "-C", dest.path, "--no-same-owner", "--no-same-permissions"]
        do {
            try run(args)
        } catch let e as Archive.Failure where Self.isCharsetError(e) {
            // Old Windows zips store names in a DOS code page (e.g. "à" as 0x85): decode them as CP850.
            for item in (try? FileManager.default.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: item)
            }
            try run(["--options", "hdrcharset=CP850"] + args)
        }
    }

    static func isCharsetError(_ e: Archive.Failure) -> Bool {
        e.errorDescription?.contains("Illegal byte sequence") == true
    }

    public func list(_ archive: URL) throws -> [String] {
        String(decoding: try run(["-t", "-f", archive.path]), as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    public func read(_ archive: URL, entry: String) throws -> Data {
        // bsdtar treats names as patterns: refuse names that would match something else.
        guard !entry.contains(where: { "*?[]\\".contains($0) }) else { throw Archive.Failure(errorDescription: "Nom d'entrée non pris en charge") }
        return try run(["-x", "-O", "-f", archive.path, entry])
    }

    public func createZip(at output: URL, from base: URL, entries: [String]) throws {
        try run(["-c", "--format", "zip", "-f", output.path, "-C", base.path] + entries)
    }

    @discardableResult
    private func run(_ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = Self.bsdtar
        p.arguments = args
        let err = Pipe()
        let out = Pipe()
        p.standardError = err
        p.standardOutput = out
        try p.run()
        // Read both pipes concurrently so a large output can't block the process.
        nonisolated(unsafe) var msg = Data()
        let reader = Thread { msg = err.fileHandleForReading.readDataToEndOfFile() }
        reader.start()
        let output = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        while !reader.isFinished { usleep(1000) }
        guard p.terminationStatus == 0 else {
            let text = String(decoding: msg, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Archive.Failure(errorDescription: "Archive illisible : \(text.isEmpty ? "erreur \(p.terminationStatus)" : text)")
        }
        return output
    }
}
#endif
