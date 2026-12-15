import Foundation
import SWCompression
import ZIPFoundation

/// Pure-Swift archive backend, for platforms without bsdtar (iOS). Available on macOS too (tests).
///
/// - zip (and `.pk`): ZIPFoundation, streamed (large packs never sit in memory), deflate on creation.
/// - 7z (LZMA, LZMA2, Deflate, BZip2; not PPMd/BCJ2), tar, tar.gz, tar.xz, tar.bz2: SWCompression, in memory.
/// - rar: not supported.
///
/// The format comes from the file's signature, not its extension.
public struct SwiftArchiveBackend: ArchiveBackend {
    public init() {}

    enum Kind { case zip, sevenZip, tar, gzip, xz, bzip2, rar, unknown }

    static func kind(of url: URL) throws -> Kind {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = [UInt8](try handle.read(upToCount: 512) ?? Data())
        func starts(_ sig: [UInt8]) -> Bool { head.count >= sig.count && Array(head.prefix(sig.count)) == sig }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) { return .zip }
        if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
        if starts([0x1F, 0x8B]) { return .gzip }
        if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .xz }
        if starts([0x42, 0x5A, 0x68]) { return .bzip2 }
        if starts([0x52, 0x61, 0x72, 0x21]) { return .rar }
        if head.count >= 262, Array(head[257..<262]) == Array("ustar".utf8) { return .tar }
        return .unknown
    }

    // MARK: ArchiveBackend

    public func extract(_ archive: URL, into dest: URL) throws {
        try wrap {
            switch try Self.kind(of: archive) {
            case .zip:
                let zip = try openZip(archive)
                for (name, entry) in Self.entries(of: zip) {
                    let target = try Archive.destination(of: name, in: dest)
                    guard target.standardizedFileURL.path != dest.standardizedFileURL.path else { continue }
                    switch entry.type {
                    case .directory:
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    case .file:
                        // A duplicate name keeps the last copy, like bsdtar.
                        try? FileManager.default.removeItem(at: target)
                        _ = try zip.extract(entry, to: target)
                    case .symlink:
                        continue // never materialize links from an untrusted archive
                    }
                }
            default:
                for item in try containerEntries(archive, withData: true) {
                    let target = try Archive.destination(of: item.name, in: dest)
                    guard target.standardizedFileURL.path != dest.standardizedFileURL.path else { continue }
                    if item.isDirectory {
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    } else if let data = item.data {
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try data.write(to: target)
                    }
                }
            }
        }
    }

    public func list(_ archive: URL) throws -> [String] {
        try wrap {
            switch try Self.kind(of: archive) {
            case .zip:
                return Self.entries(of: try openZip(archive)).map { $0.entry.type == .directory && !$0.name.hasSuffix("/") ? $0.name + "/" : $0.name }
            default:
                return try containerEntries(archive, withData: false).map { $0.isDirectory && !$0.name.hasSuffix("/") ? $0.name + "/" : $0.name }
            }
        }
    }

    public func read(_ archive: URL, entry name: String) throws -> Data {
        try wrap {
            switch try Self.kind(of: archive) {
            case .zip:
                let zip = try openZip(archive)
                guard let entry = Self.entries(of: zip).first(where: { $0.name == name && $0.entry.type == .file })?.entry else {
                    throw Archive.Failure(errorDescription: "Archive illisible : « \(name) » introuvable")
                }
                var out = Data()
                _ = try zip.extract(entry) { out.append($0) }
                return out
            default:
                guard let data = try containerEntries(archive, withData: true).first(where: { $0.name == name && !$0.isDirectory })?.data else {
                    throw Archive.Failure(errorDescription: "Archive illisible : « \(name) » introuvable")
                }
                return data
            }
        }
    }

    public func createZip(at output: URL, from base: URL, entries: [String]) throws {
        try wrap {
            let zip = try ZIPFoundation.Archive(url: output, accessMode: .create)
            let fm = FileManager.default
            for entry in entries {
                var isDir: ObjCBool = false
                let url = base.appendingPathComponent(entry)
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                    throw Archive.Failure(errorDescription: "Fichier introuvable : \(entry)")
                }
                try zip.addEntry(with: entry, relativeTo: base, compressionMethod: .deflate)
                guard isDir.boolValue else { continue }
                // Directories are added recursively, in a stable order.
                let children = (fm.enumerator(atPath: url.path)?.allObjects as? [String] ?? []).sorted()
                for child in children {
                    let path = entry.hasSuffix("/") ? entry + child : entry + "/" + child
                    var childIsDir: ObjCBool = false
                    let childURL = base.appendingPathComponent(path)
                    fm.fileExists(atPath: childURL.path, isDirectory: &childIsDir)
                    if (try? childURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
                    try zip.addEntry(with: path, relativeTo: base, compressionMethod: childIsDir.boolValue ? .none : .deflate)
                }
            }
        }
    }

    // MARK: Zip

    private func openZip(_ url: URL) throws -> ZIPFoundation.Archive {
        do {
            return try ZIPFoundation.Archive(url: url, accessMode: .read)
        } catch {
            throw Archive.Failure(errorDescription: "Archive illisible : zip endommagé ou incomplet.")
        }
    }

    /// Code page 850 (Western European DOS), what old Windows zippers use for accented names.
    private static let cp850 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatin1.rawValue)))

    /// Entries with their decoded names. Names without the UTF-8 flag are tried as UTF-8 first
    /// (most zippers write UTF-8 without saying so), then as CP850, like the macOS backend.
    static func entries(of zip: ZIPFoundation.Archive) -> [(name: String, entry: Entry)] {
        zip.map { entry in
            var name = entry.path(using: .utf8)
            if name.isEmpty { name = entry.path(using: cp850) }
            if name.isEmpty { name = entry.path }
            return (name, entry)
        }
    }

    // MARK: 7z, tar…

    private struct Item {
        var name: String
        var isDirectory: Bool
        var data: Data?
    }

    /// Entries of a non-zip container. Without `withData` only the headers are read when the format allows it.
    private func containerEntries(_ url: URL, withData: Bool) throws -> [Item] {
        let kind = try Self.kind(of: url)
        let raw = try Data(contentsOf: url, options: .alwaysMapped)
        func usable(_ type: ContainerEntryType) -> Bool { type == .regular || type == .contiguous || type == .directory }
        switch kind {
        case .sevenZip:
            if withData {
                return try SevenZipContainer.open(container: raw).filter { usable($0.info.type) }
                    .map { Item(name: $0.info.name, isDirectory: $0.info.type == .directory, data: $0.data ?? Data()) }
            }
            return try SevenZipContainer.info(container: raw).filter { usable($0.type) }
                .map { Item(name: $0.name, isDirectory: $0.type == .directory, data: nil) }
        case .tar, .gzip, .xz, .bzip2:
            let tar: Data
            switch kind {
            case .gzip: tar = try GzipArchive.unarchive(archive: raw)
            case .xz: tar = try XZArchive.unarchive(archive: raw)
            case .bzip2: tar = try BZip2.decompress(data: raw)
            default: tar = raw
            }
            if withData {
                return try TarContainer.open(container: tar).filter { usable($0.info.type) }
                    .map { Item(name: $0.info.name, isDirectory: $0.info.type == .directory, data: $0.data ?? Data()) }
            }
            return try TarContainer.info(container: tar).filter { usable($0.type) }
                .map { Item(name: $0.name, isDirectory: $0.type == .directory, data: nil) }
        case .rar:
            throw Archive.Failure(errorDescription: "Les archives RAR ne sont pas prises en charge sur iPhone : utilise un zip ou un 7z.")
        case .zip, .unknown:
            throw Archive.Failure(errorDescription: "Archive illisible : format non reconnu (zip, 7z ou tar attendu).")
        }
    }

    // MARK: Errors

    private func wrap<T>(_ work: () throws -> T) throws -> T {
        do {
            return try work()
        } catch let e as Archive.Failure {
            throw e
        } catch let e as SevenZipError {
            switch e {
            case .compressionNotSupported:
                throw Archive.Failure(errorDescription: "Cette archive 7z utilise une compression non prise en charge sur iPhone (PPMd, BCJ2…) : recompresse-la en zip.")
            case .encryptionNotSupported:
                throw Archive.Failure(errorDescription: "Archive protégée par mot de passe : non prise en charge.")
            default:
                throw Archive.Failure(errorDescription: "Archive 7z illisible (\(e)).")
            }
        } catch let e as CocoaError where e.code == .fileWriteOutOfSpace {
            throw Archive.Failure(errorDescription: "Plus assez de place pour décompresser l'archive.")
        } catch {
            throw Archive.Failure(errorDescription: "Archive illisible : \(error.localizedDescription)")
        }
    }
}
