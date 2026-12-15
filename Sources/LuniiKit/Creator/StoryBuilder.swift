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
        func nodeID(_ kind: String, _ i: Int) -> String { UUID(nameBased: "\(project.id.uuidString)/\(kind)/\(i)").uuidString.lowercased() }
        let menu = nodeID("menu", 0)
        var stages: [[String: Any]] = [[
            "uuid": project.id.uuidString.lowercased(), "type": "cover", "name": title, "squareOne": true,
            "image": coverImage, "audio": coverVoice,
            "okTransition": ["actionNode": menu, "optionIndex": 0], "homeTransition": NSNull(),
            "controlSettings": ["wheel": false, "ok": true, "home": false, "pause": false, "autoplay": false],
        ]]
        var actions: [[String: Any]] = []
        var titles: [String] = []
        let n = project.episodes.count
        for (i, ep) in project.episodes.enumerated() {
            let epTitle = ep.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Épisode \(i + 1)" : ep.title
            progress("Épisode \(i + 1) sur \(n) : \(epTitle)")
            let img = try image(ep.image, title: epTitle, subtitle: n > 1 ? "\(i + 1) / \(n)" : nil, name: "ep\(i + 1)")
            let announce = try await voice(ep.announcement, text: epTitle, name: "ep\(i + 1)-titre")
            guard let audio = ep.audio else { continue }
            let story = try sound(media(audio), name: "ep\(i + 1)-histoire", normalize: normalize)
            let titleID = nodeID("title", i), storyID = nodeID("story", i), play = nodeID("play", i)
            titles.append(titleID)
            stages.append([
                "uuid": titleID, "type": "menu.optionstage", "name": epTitle, "image": img, "audio": announce,
                "okTransition": ["actionNode": play, "optionIndex": 0], "homeTransition": NSNull(),
                "controlSettings": ["wheel": true, "ok": true, "home": true, "pause": false, "autoplay": false],
            ])
            stages.append([
                "uuid": storyID, "type": "story", "name": epTitle, "image": NSNull(), "audio": story,
                // At the end, the menu shows the next episode; "home" goes back to this one.
                "okTransition": ["actionNode": menu, "optionIndex": (i + 1) % n], "homeTransition": ["actionNode": menu, "optionIndex": i],
                "controlSettings": ["wheel": false, "ok": false, "home": true, "pause": true, "autoplay": true],
            ])
            actions.append(["id": play, "name": epTitle, "options": [storyID]])
        }
        actions.insert(["id": menu, "name": "Menu", "options": titles], at: 0)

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
