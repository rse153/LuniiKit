import Foundation

/// Turns a `StoryProject` into a STUdio pack (zip with `story.json` and `assets/`),
/// which installs on every Lunii model and in the library like any community story.
public struct StoryBuilder: Sendable {
    public var store: StoryProjectStore
    public var normalize: Bool

    public init(store: StoryProjectStore, normalize: Bool = true) {
        self.store = store
        self.normalize = normalize
    }

    /// Builds the pack at `output`. `progress` gets a short French description of each step.
    public func build(_ project: StoryProject, to output: URL, progress: @Sendable (String) -> Void = { _ in }) async throws {
        if let p = project.problems.first { throw StorytellerError.incompatible(p) }
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("lunii-build-\(UUID().uuidString)", isDirectory: true)
        let assets = staging.appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        func media(_ name: String) -> URL { store.mediaURL(name, in: project) }
        func image(_ file: String?, title: String, subtitle: String?, name: String) throws -> String {
            let png = try file.map { try StoryArt.fitted(Data(contentsOf: media($0))) } ?? StoryArt.titleCard(title, subtitle: subtitle)
            try png.write(to: assets.appendingPathComponent(name + ".png"))
            return name + ".png"
        }
        func sound(_ url: URL, name: String, normalize: Bool) throws -> String {
            let data = try Data(contentsOf: url)
            let mp3 = normalize || AudioConverter.needsTranscoding(fileName: url.lastPathComponent, data: data)
                ? try AudioConverter.transcode(url, normalize: normalize) : data
            try mp3.write(to: assets.appendingPathComponent(name + ".mp3"))
            return name + ".mp3"
        }
        func voice(_ v: StoryProject.Voice, text: String, name: String) async throws -> String {
            switch v {
            case .file(let f): return try sound(media(f), name: name, normalize: normalize)
            case .synthesized:
                let wav = staging.appendingPathComponent(name + ".wav")
                try await SpeechVoice.speak(text, voice: project.voiceIdentifier, to: wav)
                return try sound(wav, name: name, normalize: false)
            }
        }

        let title = project.title.trimmingCharacters(in: .whitespaces)
        progress("Écran titre")
        let coverImage = try image(project.cover, title: title, subtitle: nil, name: "cover")
        try fm.copyItem(at: assets.appendingPathComponent(coverImage), to: staging.appendingPathComponent("thumbnail.png"))
        let coverVoice = try await voice(project.announcement, text: title, name: "cover")

        // Node ids: stable across builds, so the story keeps its identity on the device.
        func nodeID(_ kind: String, _ id: UUID) -> String { UUID(nameBased: "\(project.id.uuidString)/\(kind)/\(id.uuidString)").uuidString.lowercased() }
        let rootMenu = UUID(nameBased: "\(project.id.uuidString)/menu/0").uuidString.lowercased()
        var stages: [[String: Any]] = [[
            "uuid": project.id.uuidString.lowercased(), "type": "cover", "name": title, "squareOne": true,
            "image": coverImage, "audio": coverVoice,
            "okTransition": ["actionNode": rootMenu, "optionIndex": 0], "homeTransition": NSNull(),
            "controlSettings": ["wheel": false, "ok": true, "home": false, "pause": false, "autoplay": false],
        ]]
        var actions: [[String: Any]] = []

        /// One menu level: where it is, and whether its owner tells a story before offering it (a choice).
        struct Frame { var menu: String; var count: Int; var index: Int; var isChoice: Bool }
        let total = project.allEpisodes.count
        var done = 0
        var asset = 0

        func transition(_ menu: String, _ index: Int) -> [String: Any] { ["actionNode": menu, "optionIndex": index] }

        /// Where the device goes when a story without choices ends: the next entry of the nearest
        /// plain menu (after an adventure's last choice, back to the main list).
        func returnTarget(_ frames: [Frame]) -> [String: Any] {
            let f = frames.last { !$0.isChoice } ?? frames[0]
            return transition(f.menu, (f.index + 1) % f.count)
        }

        func addList(_ list: [StoryProject.Episode], menu: String, isChoice: Bool, parents: [Frame]) async throws {
            var options: [String] = []
            for (i, ep) in list.enumerated() {
                let frames = parents + [Frame(menu: menu, count: list.count, index: i, isChoice: isChoice)]
                let epTitle = ep.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Épisode \(i + 1)" : ep.title
                done += 1
                asset += 1
                progress("\(done) sur \(total) : \(epTitle)")
                let img = try image(ep.image, title: epTitle, subtitle: list.count > 1 ? "\(i + 1) / \(list.count)" : nil, name: "n\(asset)")
                let announce = try await voice(ep.announcement, text: epTitle, name: "n\(asset)-titre")
                let titleID = nodeID("title", ep.id), childMenu = nodeID("menu", ep.id)
                options.append(titleID)
                let up: Any = parents.last.map { transition($0.menu, $0.index) } ?? NSNull()
                var titleStage: [String: Any] = [
                    "uuid": titleID, "type": "menu.optionstage", "name": epTitle, "image": img, "audio": announce,
                    "homeTransition": up,
                    "controlSettings": ["wheel": true, "ok": true, "home": true, "pause": false, "autoplay": false],
                ]
                if let audio = ep.audio {
                    let storyID = nodeID("story", ep.id), play = nodeID("play", ep.id)
                    let story = try converted[ep.id] ?? sound(media(audio), name: "n\(asset)-histoire", normalize: normalize)
                    titleStage["okTransition"] = transition(play, 0)
                    stages.append(titleStage)
                    stages.append([
                        "uuid": storyID, "type": "story", "name": epTitle, "image": NSNull(), "audio": story,
                        "okTransition": ep.children.isEmpty ? returnTarget(frames) : transition(childMenu, 0),
                        "homeTransition": transition(menu, i),
                        "controlSettings": ["wheel": false, "ok": false, "home": true, "pause": true, "autoplay": true],
                    ])
                    actions.append(["id": play, "name": epTitle, "options": [storyID]])
                } else {
                    titleStage["okTransition"] = transition(childMenu, 0)
                    stages.append(titleStage)
                }
                if !ep.children.isEmpty {
                    try await addList(ep.children, menu: childMenu, isChoice: ep.audio != nil, parents: frames)
                }
            }
            actions.append(["id": menu, "name": "Menu", "options": options])
        }
        // The stories themselves are the slow part (decoding, loudness): converted in parallel first.
        let stories = project.allEpisodes.compactMap { e in e.audio.map { (e.id, media($0)) } }
        var converted: [UUID: String] = [:]
        let shouldNormalize = self.normalize
        let width = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        progress("Conversion des sons (\(stories.count))")
        try await withThrowingTaskGroup(of: (UUID, String).self) { group in
            var next = 0
            func launch() {
                guard next < stories.count else { return }
                let (id, url) = stories[next]
                let name = "s\(next + 1).mp3"
                next += 1
                group.addTask { (id, try sound(url, name: name, normalize: shouldNormalize)) }
            }
            for _ in 0..<width { launch() }
            for try await (id, name) in group {
                converted[id] = name
                progress("Sons convertis : \(converted.count) sur \(stories.count)")
                launch()
            }
        }
        try await addList(project.episodes, menu: rootMenu, isChoice: false, parents: [])

        let json: [String: Any] = [
            "format": "v1", "version": max(1, project.version), "title": title, "description": project.description,
            "nightModeAvailable": project.nightMode, "stageNodes": stages, "actionNodes": actions,
        ]
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            .write(to: staging.appendingPathComponent("story.json"))
        progress("Création du pack")
        let entries = ["story.json", "thumbnail.png"] + (try fm.contentsOfDirectory(atPath: assets.path)).sorted().map { "assets/" + $0 }
        try Archive.createZip(at: output, from: staging, entries: entries)
    }

    /// File name for a built pack: "Titre (créée).zip".
    public static func fileName(for project: StoryProject) -> String {
        let safe = project.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        return (safe.isEmpty ? "Histoire" : safe) + ".zip"
    }
}
