import Foundation

/// A story made from the user's own audio files: a title screen, then a menu of episodes
/// turned with the wheel. An episode can lead to choices ("the forest or the sea?"), which are
/// episodes too, so a project is a tree. Saved as `project.json` plus a `media/` folder.
public struct StoryProject: Codable, Identifiable, Sendable, Hashable {
    /// Where an announcement (the voice saying a title) comes from.
    public enum Voice: Codable, Sendable, Hashable {
        /// Read aloud by the system voice from the title.
        case synthesized
        /// A file in the project's media folder (imported or recorded).
        case file(String)
    }

    public struct Episode: Codable, Identifiable, Sendable, Hashable {
        public var id = UUID()
        public var title: String
        /// Image file in `media/`; nil: a card with the title is generated.
        public var image: String?
        public var announcement: Voice = .synthesized
        /// The story itself, a file in `media/`. Without audio, the episode is a folder: OK opens its choices.
        public var audio: String?
        /// Choices offered after the audio (or right away when there is none).
        public var children: [Episode] = []
        /// Where the audio came from (podcast episode URL), to avoid importing it twice.
        public var source: String?

        public init(title: String, audio: String? = nil) {
            self.title = title
            self.audio = audio
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            image = try c.decodeIfPresent(String.self, forKey: .image)
            announcement = try c.decodeIfPresent(Voice.self, forKey: .announcement) ?? .synthesized
            audio = try c.decodeIfPresent(String.self, forKey: .audio)
            children = try c.decodeIfPresent([Episode].self, forKey: .children) ?? []
            source = try c.decodeIfPresent(String.self, forKey: .source)
        }

        /// This episode and all its descendants.
        public var all: [Episode] { [self] + children.flatMap(\.all) }
    }

    public var id = UUID()
    public var title: String
    public var description = ""
    public var nightMode = false
    public var cover: String?
    public var announcement: Voice = .synthesized
    public var episodes: [Episode] = []
    /// System voice used for synthesized announcements (nil: best French voice).
    public var voiceIdentifier: String?
    /// Increased at each build, so the device sees a new version.
    public var version = 0
    public var modified = Date()
    /// RSS feed the episodes were imported from, to fetch new ones later.
    public var podcastFeed: URL?

    public init(title: String) { self.title = title }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        nightMode = try c.decodeIfPresent(Bool.self, forKey: .nightMode) ?? false
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        announcement = try c.decodeIfPresent(Voice.self, forKey: .announcement) ?? .synthesized
        episodes = try c.decodeIfPresent([Episode].self, forKey: .episodes) ?? []
        voiceIdentifier = try c.decodeIfPresent(String.self, forKey: .voiceIdentifier)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? Date()
        podcastFeed = try c.decodeIfPresent(URL.self, forKey: .podcastFeed)
    }

    /// Every episode, choices included, depth first.
    public var allEpisodes: [Episode] { episodes.flatMap(\.all) }

    /// Finds an episode anywhere in the tree and lets `body` change it.
    public mutating func updateEpisode(_ id: UUID, _ body: (inout Episode) -> Void) {
        func walk(_ list: inout [Episode]) -> Bool {
            for i in list.indices {
                if list[i].id == id { body(&list[i]); return true }
                if walk(&list[i].children) { return true }
            }
            return false
        }
        _ = walk(&episodes)
    }

    /// What still prevents building the story.
    public var problems: [String] {
        var p: [String] = []
        if title.trimmingCharacters(in: .whitespaces).isEmpty { p.append("Donne un titre à l'histoire.") }
        if episodes.isEmpty { p.append("Ajoute au moins un épisode (glisse des fichiers audio).") }
        for e in allEpisodes where e.audio == nil && e.children.isEmpty {
            p.append("« \(e.title.isEmpty ? "Sans titre" : e.title) » n'a ni son ni choix.")
        }
        return p
    }
}

/// Projects saved under the app's support folder: one folder per project.
public final class StoryProjectStore: @unchecked Sendable {
    public let folder: URL

    public init(paths: AppPaths = .standard) { folder = paths.creations }

    public func directory(of project: StoryProject) -> URL { folder.appendingPathComponent(project.id.uuidString, isDirectory: true) }
    public func media(of project: StoryProject) -> URL { directory(of: project).appendingPathComponent("media", isDirectory: true) }
    public func mediaURL(_ name: String, in project: StoryProject) -> URL { media(of: project).appendingPathComponent(name) }

    public func list() -> [StoryProject] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("project.json"))).flatMap { try? JSONDecoder.backup.decode(StoryProject.self, from: $0) }
        }.sorted { $0.modified > $1.modified }
    }

    public func save(_ project: StoryProject) throws {
        try FileManager.default.createDirectory(at: media(of: project), withIntermediateDirectories: true)
        try JSONEncoder.backup.encode(project).write(to: directory(of: project).appendingPathComponent("project.json"), options: .atomic)
    }

    public func delete(_ project: StoryProject) throws {
        try FileManager.default.removeItem(at: directory(of: project))
    }

    /// Copies a file into the project's media folder under a fresh name; returns that name.
    public func importMedia(_ url: URL, into project: StoryProject) throws -> String {
        try FileManager.default.createDirectory(at: media(of: project), withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension.lowercased()
        let name = UUID().uuidString.lowercased() + "." + ext
        try FileManager.default.copyItem(at: url, to: mediaURL(name, in: project))
        return name
    }

    /// Stores data (a recording, a synthesized voice…) in the media folder; returns its name.
    public func storeMedia(_ data: Data, ext: String, into project: StoryProject) throws -> String {
        try FileManager.default.createDirectory(at: media(of: project), withIntermediateDirectories: true)
        let name = UUID().uuidString.lowercased() + "." + ext
        try data.write(to: mediaURL(name, in: project))
        return name
    }

    /// Removes media files no longer referenced by the project.
    public func pruneMedia(of project: StoryProject) {
        var used = Set([project.cover].compactMap { $0 })
        if case .file(let f) = project.announcement { used.insert(f) }
        for e in project.allEpisodes {
            if let i = e.image { used.insert(i) }
            if let a = e.audio { used.insert(a) }
            if case .file(let f) = e.announcement { used.insert(f) }
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: media(of: project).path)) ?? []
        for f in files where !used.contains(f) { try? FileManager.default.removeItem(at: mediaURL(f, in: project)) }
    }
}
