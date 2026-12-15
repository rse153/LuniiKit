import Foundation

extension Storyteller {
    /// Decrypted copy of an installed story, as a pack that can be installed on another device.
    public func plainPack(of story: DeviceStory, catalog: StoryCatalog?) throws -> StoryPack {
        let dir = directory(of: story)
        let files = PackReader.listFiles(dir)
        let fm = FileManager.default
        let staging = Staging(fm.temporaryDirectory.appendingPathComponent("lunii-plain-\(UUID().uuidString)", isDirectory: true))
        try fm.createDirectory(at: staging.url, withIntermediateDirectories: true)
        func put(_ rel: String, _ data: Data) throws -> URL {
            let url = staging.url.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        }

        var out: [StoryPack.File] = []
        let format: StoryPack.Format
        if files.contains(where: { $0.hasSuffix(".lsf") }) {
            guard case .flam(let m) = device else { throw StorytellerError.incompatible("Histoire Flam inattendue") }
            format = .flamPlain
            for rel in files where rel != "key" && rel != "bt" {
                var data = try Data(contentsOf: dir.appendingPathComponent(rel))
                let whole = rel.hasSuffix(".lsf") || rel == "info"
                if whole { data = try FlamMetadata.decryptWhole(data, key: m.storyKey, iv: m.storyIV) }
                out.append(.init(path: rel, payload: .file(try put(rel, data)), transform: whole ? .flamWholeFile(from: nil) : .none, encrypt: false))
            }
        } else {
            let issues = problems(in: dir)
            guard issues.isEmpty else { throw StorytellerError.integrity("Histoire illisible : \(issues.prefix(3).joined(separator: ", "))") }
            format = .luniiPlain
            let cipher = storyCipher(at: dir)
            for rel in files where PackReader.isLuniiStoryFile(rel) && luniiDevicePath(rel) == rel {
                var data = try Data(contentsOf: dir.appendingPathComponent(rel))
                let plainFile = rel == "ni" || rel == "nm"
                if !plainFile, let cipher { data = cipher.decryptHeader(data) }
                out.append(.init(path: rel, payload: .file(try put(rel, data)), transform: .none, encrypt: !plainFile))
            }
        }
        let info = catalog?.info(for: story.uuid)
        var pack = StoryPack(format: format, uuid: story.uuid, title: info?.title, description: info?.description,
                             thumbnail: catalog?.cachedThumbnail(for: story.uuid),
                             nightMode: out.contains { $0.path == "nm" }, files: out, source: dir)
        pack.staging = staging
        return pack
    }
}
