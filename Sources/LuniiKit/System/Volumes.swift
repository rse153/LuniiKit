import Foundation

/// Care for FAT story cards. Discovery and eject are macOS-only (on iOS the user picks the card folder).
public enum Volumes {
    #if os(macOS)
    /// What a look at the mounted volumes found.
    public struct Scan: Sendable {
        /// Mounted Lunii / Flam cards.
        public var storytellers: [URL] = []
        /// Removable volumes macOS refused to let us read ("Removable volumes" permission not granted):
        /// to `fileExists` they look exactly like volumes without a `.md`, so they would otherwise pass unnoticed.
        public var denied: [URL] = []
    }

    public static func scan() -> Scan {
        let keys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey]
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var scan = Scan()
        for url in vols where url.path != "/" {
            if Storyteller.isStoryteller(url) { scan.storytellers.append(url); continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.volumeIsInternal != true, values?.volumeIsRemovable == true || values?.volumeIsEjectable == true else { continue }
            do { _ = try FileManager.default.contentsOfDirectory(atPath: url.path) }
            catch let error as NSError where error.isPermissionDenied { scan.denied.append(url) }
            catch {}
        }
        return scan
    }

    /// Mounted Lunii / Flam volumes.
    public static func storytellers() -> [URL] { scan().storytellers }
    #endif

    /// Stops Spotlight indexing and removes Finder litter (`._*` AppleDouble files, `.DS_Store`)
    /// that macOS leaves on FAT cards and that confuse the devices.
    @discardableResult
    public static func clean(_ root: URL) -> Int {
        let fm = FileManager.default
        let never = root.appendingPathComponent(".metadata_never_index")
        if !fm.fileExists(atPath: never.path) { fm.createFile(atPath: never.path, contents: Data()) }
        var removed = 0
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return 0 }
        for case let url as URL in e {
            let name = url.lastPathComponent
            if name == ".Spotlight-V100" || name == ".fseventsd" || name == ".Trashes" { e.skipDescendants(); continue }
            if name.hasPrefix("._") || name == ".DS_Store" {
                if (try? fm.removeItem(at: url)) != nil { removed += 1 }
            }
        }
        return removed
    }

    #if os(macOS)
    /// Cleans then unmounts and ejects the card.
    public static func eject(_ root: URL) async throws {
        clean(root)
        try await FileManager.default.unmountVolume(at: root, options: [.allPartitionsAndEjectDisk])
    }
    #endif
}

extension NSError {
    /// EPERM / EACCES, whether reported by Cocoa or POSIX (TCC denials come as `NSFileReadNoPermissionError`).
    var isPermissionDenied: Bool {
        if domain == NSCocoaErrorDomain, code == NSFileReadNoPermissionError { return true }
        if domain == NSPOSIXErrorDomain, code == Int(EPERM) || code == Int(EACCES) { return true }
        if let underlying = userInfo[NSUnderlyingErrorKey] as? NSError { return underlying.isPermissionDenied }
        return false
    }
}
