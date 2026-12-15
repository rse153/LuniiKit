import Foundation

/// Care for FAT story cards. Discovery and eject are macOS-only (on iOS the user picks the card folder).
public enum Volumes {
    #if os(macOS)
    /// Mounted Lunii / Flam volumes.
    public static func storytellers() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsLocalKey]
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return vols.filter { $0.path != "/" && Storyteller.isStoryteller($0) }
    }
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
