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

    private static func run(_ args: [String]) throws {
        let p = Process()
        p.executableURL = bsdtar
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let msg = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let text = String(decoding: msg, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(errorDescription: "Archive illisible : \(text.isEmpty ? "erreur \(p.terminationStatus)" : text)")
        }
    }
}
