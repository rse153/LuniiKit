import AppKit
import AVFoundation
import LuniiKit
import Observation

extension AppModel {
    var selectedProject: StoryProject? { projects.first { $0.id == selectedProjectID } }

    func newProject() {
        var p = StoryProject(title: "Nouvelle histoire")
        p.voiceIdentifier = SpeechVoice.defaultVoice?.id
        save(p)
        selectedProjectID = p.id
    }

    /// Saves a project (called on every edit: the file is small).
    func save(_ project: StoryProject) {
        var p = project
        p.modified = Date()
        do { try projectStore.save(p) } catch { self.error("Impossible d'enregistrer « \(p.title) » : \(error.localizedDescription)") }
        if let i = projects.firstIndex(where: { $0.id == p.id }) { projects[i] = p } else { projects.insert(p, at: 0) }
    }

    func deleteProject(_ project: StoryProject) {
        try? projectStore.delete(project)
        projects.removeAll { $0.id == project.id }
        if selectedProjectID == project.id { selectedProjectID = projects.first?.id }
    }

    /// Imports a file into the project's media; returns its media name.
    func importMedia(_ url: URL, into project: StoryProject) -> String? {
        do { return try projectStore.importMedia(url, into: project) } catch {
            self.error("\(url.lastPathComponent) : \(error.localizedDescription)")
            return nil
        }
    }

    /// Dropped or chosen audio files become new episodes, titled from their file names.
    func addEpisodes(_ urls: [URL], to project: StoryProject) {
        var p = project
        let audio = CreatorTools.files(in: urls).filter { CreatorTools.audioExtensions.contains($0.pathExtension.lowercased()) }
        for url in audio {
            guard let name = importMedia(url, into: p) else { continue }
            p.episodes.append(.init(title: CreatorTools.episodeTitle(url), audio: name))
        }
        if audio.isEmpty { alert = "Glisse des fichiers audio (MP3, M4A, WAV, FLAC, OGG…)." }
        save(p)
    }

    /// Builds the pack into a temporary file.
    private func buildPack(_ project: StoryProject) async throws -> URL {
        var p = project
        p.version += 1
        save(p)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-creation-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(StoryBuilder.fileName(for: p))
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let builder = StoryBuilder(store: projectStore)
        let built = p
        try await builder.build(built, to: out) { step in
            Task { @MainActor in self.creatorBusy = step }
        }
        return out
    }

    private func withBuilt(_ project: StoryProject, _ body: @escaping (URL) async throws -> Void) {
        guard creatorBusy == nil else { return }
        if let problem = project.problems.first { alert = problem; return }
        creatorBusy = "Préparation"
        Task {
            defer { creatorBusy = nil }
            do {
                let url = try await buildPack(project)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                try await body(url)
            } catch {
                self.error("« \(project.title) » : \(error.localizedDescription)")
            }
        }
    }

    /// Adds the story to the library, or replaces the previous version there.
    func publishToLibrary(_ project: StoryProject, thenInstall: Bool = false) {
        withBuilt(project) { [self] url in
            let lib = library, catalog = catalog
            let dest: URL = try await Task.detached {
                if let old = lib.item(for: project.id) {
                    let target = lib.url(of: old)
                    _ = try FileManager.default.replaceItemAt(target, withItemAt: url)
                    return target
                }
                guard let item = try lib.add(url, catalog: catalog) else { throw CocoaError(.fileWriteUnknown) }
                return lib.url(of: item)
            }.value
            // The cover may have changed: forget the cached one.
            if let data = PackReader.coverImage(dest) {
                catalog.storeThumbnail(data, for: project.id)
                thumbnails[project.id] = NSImage(data: data)
            }
            catalog.addThirdParty(uuid: project.id, title: project.title, description: project.description, thumbnail: nil)
            success("« \(project.title) » est dans la bibliothèque.")
            rescanLibrary()
            if thenInstall { install([dest]) }
        }
    }

    func exportProject(_ project: StoryProject) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = StoryBuilder.fileName(for: project)
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let target = panel.url else { return }
        withBuilt(project) { [self] url in
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: url, to: target)
            success("« \(project.title) » exportée : \(target.path)")
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
    }

    func listenProject(_ project: StoryProject) {
        withBuilt(project) { [self] url in
            // Keep a copy: the simulator reads the pack while it plays.
            let keep = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-ecoute-\(project.id.uuidString).zip")
            try? FileManager.default.removeItem(at: keep)
            try FileManager.default.copyItem(at: url, to: keep)
            simulate(pack: keep, title: project.title)
        }
    }
}

// MARK: Podcasts and splitting

extension AppModel {
    /// Downloads podcast episodes into a project (new project when `project` is nil), newest first.
    func importPodcast(_ feed: PodcastFeed, from feedURL: URL, items: [PodcastFeed.Item], into project: StoryProject?) {
        guard creatorBusy == nil, !items.isEmpty || project == nil else { return }
        var p = project ?? {
            var p = StoryProject(title: feed.title.isEmpty ? "Podcast" : feed.title)
            p.description = StoryCatalog.stripHTML(feed.description)
            p.voiceIdentifier = SpeechVoice.defaultVoice?.id
            return p
        }()
        p.podcastFeed = feedURL
        creatorBusy = "Téléchargement"
        // Show the story being filled (the progress is displayed there).
        if project == nil { save(p) }
        selectedProjectID = p.id
        showingPodcasts = false
        showingLibrary = false
        showingCreator = true
        Task {
            defer { creatorBusy = nil }
            if p.cover == nil, let img = feed.imageURL, let file = try? await CreatorTools.download(img) {
                p.cover = importMedia(file, into: p)
                try? FileManager.default.removeItem(at: file)
            }
            var added: [StoryProject.Episode] = []
            // A serial is heard in order: oldest first, appended after what is already there.
            let ordered = feed.isSerial ? items.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) } : items
            for (i, item) in ordered.enumerated() {
                creatorBusy = "Épisode \(i + 1) sur \(ordered.count) : \(item.title)"
                do {
                    let file = try await CreatorTools.download(item.audioURL)
                    defer { try? FileManager.default.removeItem(at: file) }
                    guard let name = importMedia(file, into: p) else { continue }
                    var e = StoryProject.Episode(title: feed.menuTitle(item), audio: name)
                    e.source = item.guid
                    added.append(e)
                } catch {
                    warn("« \(item.title) » : \(error.localizedDescription)")
                }
            }
            // Merge into the latest saved version: the story may have been edited during the download.
            var latest = projects.first { $0.id == p.id } ?? p
            latest.podcastFeed = feedURL
            if latest.cover == nil { latest.cover = p.cover }
            if feed.isSerial { latest.episodes.append(contentsOf: added) } else { latest.episodes.insert(contentsOf: added, at: 0) }
            save(latest)
            podcastImport = .init(project: latest.id)
            selectedProjectID = p.id
            success("\(added.count) épisode(s) de « \(feed.title) » ajouté(s).")
        }
    }

    /// Cuts an episode's audio into parts, each a new episode (the original's choices go to the last part).
    func split(_ episode: StoryProject.Episode, of project: StoryProject, into parts: [AudioSplitter.Part],
               done: @escaping ([StoryProject.Episode]) -> Void) {
        guard creatorBusy == nil, let audio = episode.audio, parts.count > 1 else { return }
        let source = projectStore.mediaURL(audio, in: project), store = projectStore
        creatorBusy = "Découpage"
        Task {
            defer { creatorBusy = nil }
            var episodes: [StoryProject.Episode] = []
            do {
                for (i, part) in parts.enumerated() {
                    creatorBusy = "Partie \(i + 1) sur \(parts.count)"
                    let name = UUID().uuidString.lowercased() + ".mp3"
                    let out = store.mediaURL(name, in: project)
                    try await Task.detached { try AudioSplitter.extract(source, part: part, to: out) }.value
                    let base = episode.title.isEmpty ? "Partie" : episode.title
                    episodes.append(.init(title: part.title ?? "\(base) – \(i + 1)", audio: name))
                }
                episodes[episodes.count - 1].children = episode.children
                done(episodes)
                success("« \(episode.title) » découpé en \(parts.count) épisodes.")
            } catch {
                self.error("Découpage : \(error.localizedDescription)")
            }
        }
    }
}
