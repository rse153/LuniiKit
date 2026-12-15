import Foundation

/// Archive handling through macOS's built-in `bsdtar` (libarchive): reads zip, 7z (LZMA/LZMA2/PPMd/BCJ2),
/// rar, tar.* without any third-party dependency.
public enum Archive {
    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
    }

    static let bsdtar = URL(fileURLWithPath: "/usr/bin/tar")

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
            // bsdtar refuses absolute paths and ".." components by default (no -P).
            try run(["-x", "-f", archive.path, "-C", dest.path, "--no-same-owner", "--no-same-permissions"])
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
        String(decoding: try run(["-t", "-f", archive.path]), as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasSuffix("/") }
    }

    /// Content of one (small) entry, without extracting the rest.
    public static func read(_ archive: URL, entry: String) throws -> Data {
        // bsdtar treats names as patterns: refuse names that would match something else.
        guard !entry.contains(where: { "*?[]\\".contains($0) }) else { throw Failure(errorDescription: "Nom d'entrée non pris en charge") }
        return try run(["-x", "-O", "-f", archive.path, entry])
    }

    /// Creates a zip of `entries` (paths relative to `base`).
    public static func createZip(at output: URL, from base: URL, entries: [String]) throws {
        try? FileManager.default.removeItem(at: output)
        try run(["-c", "--format", "zip", "-f", output.path, "-C", base.path] + entries)
    }

    /// Symlinks from an untrusted archive could point outside the staging directory: drop them all.
    private static func removeEscapingLinks(in dir: URL) throws {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            try fm.removeItem(at: url)
        }
    }

    @discardableResult
    private static func run(_ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = bsdtar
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
            throw Failure(errorDescription: "Archive illisible : \(text.isEmpty ? "erreur \(p.terminationStatus)" : text)")
        }
        return output
    }
}
