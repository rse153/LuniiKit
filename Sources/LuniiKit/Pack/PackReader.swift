import Foundation

public enum PackReader {
    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
        init(_ m: String) { errorDescription = m }
    }

    /// Opens an archive (zip, 7z, .pk, rar…) or a directory and recognizes its story format.
    public static func open(_ url: URL) throws -> StoryPack {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw Failure("Fichier introuvable : \(url.lastPathComponent)")
        }
        if isDir.boolValue { return try read(directory: url, source: url) }
        let staging = Staging(try Archive.extract(url))
        var pack = try read(directory: staging.url, source: url)
        pack.staging = staging
        return pack
    }

    /// Regular files under `dir`, as relative paths, without macOS/Windows junk.
    static func listFiles(_ dir: URL) -> [String] {
        let base = dir.standardizedFileURL.resolvingSymlinksInPath().path
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [String] = []
        for case let url as URL in e {
            let name = url.lastPathComponent
            if name == "__MACOSX" || name == ".DS_Store" || name == "Thumbs.db" || name.hasPrefix("._") {
                if name == "__MACOSX" { e.skipDescendants() }
                continue
            }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(base + "/") else { continue }
            out.append(String(full.dropFirst(base.count + 1)))
        }
        return out.sorted()
    }

    static func read(directory dir: URL, source: URL) throws -> StoryPack {
        let files = listFiles(dir)
        func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
        func base(_ p: String) -> String { (p as NSString).lastPathComponent }

        if let uuidFile = files.first(where: { base($0) == "uuid.bin" }) {
            let root = parent(uuidFile)
            let inRoot = files.filter { root.isEmpty || $0.hasPrefix(root + "/") }
            if inRoot.contains(where: { $0.hasSuffix(".lua") }) {
                return try readFlamPlain(dir, root: root, files: inRoot, source: source)
            }
            return try readLuniiPlain(dir, root: root, files: inRoot, source: source)
        }
        if let json = files.first(where: { base($0) == "story.json" }) {
            return try readStudio(dir, root: parent(json), source: source)
        }
        if let lsf = files.first(where: { $0.hasSuffix(".lsf") }) {
            return try readFlamBackup(dir, anyFile: lsf, files: files, source: source)
        }
        // Lunii story directory: ni/li/ri/si side by side.
        let nodeDirs = Set(files.filter { base($0) == "ni" }.map(parent)).filter { d in
            ["li", "ri", "si"].allSatisfy { files.contains(d.isEmpty ? $0 : "\(d)/\($0)") }
        }
        if let storyDir = nodeDirs.sorted().first {
            return try readLuniiDirectory(dir, root: storyDir, files: files, source: source)
        }
        throw Failure("Format de pack non reconnu (ni STUdio, ni Lunii, ni Flam).")
    }

    // MARK: Lunii

    private static let luniiNodeFiles: Set<String> = ["ni", "li", "ri", "si", "nm"]

    static func isLuniiStoryFile(_ rel: String) -> Bool {
        let p = luniiDevicePath(rel)
        return luniiNodeFiles.contains(p) || p.hasPrefix("rf/") || p.hasPrefix("sf/")
    }

    private static func relative(_ path: String, to root: String) -> String {
        root.isEmpty ? path : String(path.dropFirst(root.count + 1))
    }

    private static func readLuniiPlain(_ dir: URL, root: String, files: [String], source: URL) throws -> StoryPack {
        let rootURL = root.isEmpty ? dir : dir.appendingPathComponent(root)
        let uuidData = try Data(contentsOf: rootURL.appendingPathComponent("uuid.bin"))
        guard let uuid = UUID(bytes: uuidData.prefix(16)) else { throw Failure("uuid.bin invalide") }
        var title: String?, desc: String?
        if let meta = try? Data(contentsOf: rootURL.appendingPathComponent("_metadata.json")),
           let obj = try? JSONSerialization.jsonObject(with: meta) as? [String: Any] {
            if let mu = obj["uuid"] as? String, UUID(flexible: mu) != uuid {
                throw Failure("_metadata.json ne correspond pas à uuid.bin")
            }
            title = obj["title"] as? String
            desc = obj["description"] as? String
        }
        let thumb = try? Data(contentsOf: rootURL.appendingPathComponent("_thumbnail.png"))
        var out: [StoryPack.File] = []
        var nm = false
        for f in files {
            let rel = relative(f, to: root)
            guard isLuniiStoryFile(rel) else { continue }
            let dest = luniiDevicePath(rel)
            if dest == "nm" { nm = true }
            out.append(.init(path: dest, payload: .file(dir.appendingPathComponent(f)), transform: .none,
                             encrypt: dest != "ni" && dest != "nm"))
        }
        try checkNodeFiles(out)
        return StoryPack(format: .luniiPlain, uuid: uuid, title: title, description: desc, thumbnail: thumb,
                         nightMode: nm, files: out, source: source)
    }

    private static func readLuniiDirectory(_ dir: URL, root: String, files: [String], source: URL) throws -> StoryPack {
        let rootURL = root.isEmpty ? dir : dir.appendingPathComponent(root)
        let name = root.isEmpty ? source.deletingPathExtension().lastPathComponent : (root as NSString).lastPathComponent
        // Folders are normally named after the UUID; some packs use the story title instead.
        guard let uuid = UUID(flexible: name) ?? uuidSuffix(of: source.deletingPathExtension().lastPathComponent)
                ?? uniqueOfficialMatch(name) ?? uniqueOfficialMatch(StoryPack.title(fromFileName: source)) else {
            throw Failure("Impossible de trouver l'UUID de l'histoire (le dossier devrait porter son UUID).")
        }
        let inRoot = files.filter { root.isEmpty || $0.hasPrefix(root + "/") }.map { relative($0, to: root) }
        let ri = try Data(contentsOf: rootURL.appendingPathComponent("ri"))

        let format: StoryPack.Format
        let transform: StoryPack.Transform
        var encrypt = true
        if LuniiCipher.generic.decryptHeader(ri).starts(with: Data("000\\".utf8)) {
            format = .luniiEncrypted
            transform = .decryptGenericHeader
        } else if ri.starts(with: Data("000\\".utf8)) {
            format = .luniiPlain
            transform = .none
        } else if inRoot.contains("key") && !inRoot.contains("bt") {
            format = .luniiFlamBackup
            transform = .none
            encrypt = false
        } else if inRoot.contains("bt") {
            format = .luniiV3Backup
            transform = .none
            encrypt = false
        } else {
            throw Failure("Histoire Lunii chiffrée avec une clé inconnue.")
        }

        var out: [StoryPack.File] = []
        var nm = false
        for rel in inRoot {
            let raw = format.isDeviceBound
            if !raw && !isLuniiStoryFile(rel) { continue }
            let dest = raw ? rel : luniiDevicePath(rel)
            if dest == "nm" { nm = true }
            let plainFile = dest == "ni" || dest == "nm"
            out.append(.init(path: dest, payload: .file(rootURL.appendingPathComponent(rel)),
                             transform: plainFile ? .none : transform, encrypt: encrypt && !plainFile))
        }
        try checkNodeFiles(out)
        return StoryPack(format: format, uuid: uuid, title: nil, description: nil, thumbnail: nil,
                         nightMode: nm, files: out, source: source)
    }

    /// Lunii.QT backup names look like `<SNU>.<name>.<SHORT>.zip`; the full UUID is unknown there.
    private static func uuidSuffix(of name: String) -> UUID? {
        name.split(separator: ".").reversed().lazy.compactMap { UUID(flexible: String($0)) }.first
    }

    /// Catalog used to recognise official stories by title. Loaded on first use.
    nonisolated(unsafe) public static var catalog: StoryCatalog?

    private static func uniqueOfficialMatch(_ title: String) -> UUID? {
        if catalog == nil { catalog = StoryCatalog() }
        let found = catalog!.officialUUIDs(titled: title)
        return found.count == 1 ? found[0] : nil
    }

    private static func checkNodeFiles(_ files: [StoryPack.File]) throws {
        for n in ["ni", "li", "ri", "si"] where !files.contains(where: { $0.path == n }) {
            throw Failure("Fichier \(n) manquant dans le pack.")
        }
    }

    // MARK: STUdio

    private static func readStudio(_ dir: URL, root: String, source: URL) throws -> StoryPack {
        let rootURL = root.isEmpty ? dir : dir.appendingPathComponent(root)
        let story = try StudioStory(json: try Data(contentsOf: rootURL.appendingPathComponent("story.json")))
        let assets = rootURL.appendingPathComponent("assets")
        func asset(_ name: String) throws -> URL {
            let url = assets.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { throw Failure("Ressource manquante : assets/\(name)") }
            return url
        }
        var files: [StoryPack.File] = [
            .init(path: "ni", payload: .data(story.ni), transform: .none, encrypt: false),
            .init(path: "li", payload: .data(story.li), transform: .none, encrypt: true),
            .init(path: "ri", payload: .data(story.ri), transform: .none, encrypt: true),
            .init(path: "si", payload: .data(story.si), transform: .none, encrypt: true),
        ]
        for (i, name) in story.images.enumerated() {
            files.append(.init(path: "rf/" + StudioStory.resourceName(i), payload: .file(try asset(name)),
                               transform: .image, encrypt: true))
        }
        for (i, name) in story.sounds.enumerated() {
            let payload: StoryPack.Payload = name == StudioStory.silence ? .data(AudioConverter.silence) : .file(try asset(name))
            files.append(.init(path: "sf/" + StudioStory.resourceName(i), payload: payload,
                               transform: .audio(originalName: name == StudioStory.silence ? "silence.mp3" : name), encrypt: true))
        }
        if story.nightMode { files.append(.init(path: "nm", payload: .data(Data()), transform: .none, encrypt: false)) }
        let thumb = try? Data(contentsOf: rootURL.appendingPathComponent("thumbnail.png"))
        return StoryPack(format: .studio, uuid: story.uuid, title: story.title.isEmpty ? nil : story.title, description: story.description,
                         thumbnail: thumb, nightMode: story.nightMode, files: files, source: source)
    }

    // MARK: Flam

    private static func readFlamPlain(_ dir: URL, root: String, files: [String], source: URL) throws -> StoryPack {
        let rootURL = root.isEmpty ? dir : dir.appendingPathComponent(root)
        guard let uuid = UUID(bytes: try Data(contentsOf: rootURL.appendingPathComponent("uuid.bin")).prefix(16)) else {
            throw Failure("uuid.bin invalide")
        }
        var out: [StoryPack.File] = []
        for f in files {
            let rel = relative(f, to: root)
            if ["uuid.bin", "_metadata.json", "_thumbnail.png"].contains(rel) { continue }
            let url = dir.appendingPathComponent(f)
            if rel.hasSuffix(".lua") || rel.hasSuffix(".plain") {
                let dest = rel.replacingOccurrences(of: ".plain", with: "").replacingOccurrences(of: ".lua", with: ".lsf")
                out.append(.init(path: dest, payload: .file(url), transform: .flamWholeFile(from: nil), encrypt: false))
            } else {
                out.append(.init(path: rel, payload: .file(url), transform: .none, encrypt: false))
            }
        }
        return StoryPack(format: .flamPlain, uuid: uuid, title: nil, description: nil,
                         thumbnail: try? Data(contentsOf: rootURL.appendingPathComponent("_thumbnail.png")),
                         nightMode: false, files: out, source: source)
    }

    private static func readFlamBackup(_ dir: URL, anyFile: String, files: [String], source: URL) throws -> StoryPack {
        // The story directory is the closest ancestor named after a UUID.
        var root = (anyFile as NSString).deletingLastPathComponent
        while !root.isEmpty, UUID(flexible: (root as NSString).lastPathComponent) == nil {
            root = (root as NSString).deletingLastPathComponent
        }
        guard !root.isEmpty, let uuid = UUID(flexible: (root as NSString).lastPathComponent) else {
            throw Failure("Sauvegarde Flam : dossier UUID introuvable.")
        }
        let rootURL = dir.appendingPathComponent(root)
        let inRoot = files.filter { $0.hasPrefix(root + "/") }.map { relative($0, to: root) }
        var from: LuniiCipher?
        if inRoot.contains("bt"), let bt = try? Data(contentsOf: rootURL.appendingPathComponent("bt")), bt.count >= 32 {
            from = .aes(key: bt.prefix(16), iv: bt.subdata(in: 16..<32))
        } else if !inRoot.contains("key") {
            throw Failure("Sauvegarde Flam incomplète (ni fichier key ni bt).")
        }
        var out: [StoryPack.File] = []
        for rel in inRoot {
            let url = rootURL.appendingPathComponent(rel)
            let t: StoryPack.Transform = (from != nil && (rel.hasSuffix(".lsf") || rel.hasSuffix("info")))
                ? .flamWholeFile(from: from) : .none
            out.append(.init(path: rel, payload: .file(url), transform: t, encrypt: false))
        }
        var pack = StoryPack(format: .flamBackup, uuid: uuid, title: nil, description: nil, thumbnail: nil,
                             nightMode: false, files: out, source: source)
        // A backup carrying `bt` can be re-keyed for any Flam: behave like a plain Flam story.
        if from != nil { pack.format = .flamPlain; pack.files.removeAll { $0.path == "key" } }
        return pack
    }
}
