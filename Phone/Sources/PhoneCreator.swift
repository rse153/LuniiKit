import LuniiKit
import SwiftUI
import UIKit

/// A file to hand to the share sheet.
struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// The story creator on the iPhone (same projects format as the Mac, stored in the app).
extension PhoneModel {
    func project(_ id: UUID) -> StoryProject? { projects.first { $0.id == id } }

    @discardableResult
    func newProject() -> StoryProject {
        var p = StoryProject(title: "Nouvelle histoire")
        p.voiceIdentifier = SpeechVoice.defaultVoice?.id
        save(p)
        return p
    }

    /// Saves a project (called on every edit: the file is small).
    func save(_ project: StoryProject) {
        var p = project
        p.modified = Date()
        do { try projectStore.save(p) } catch { alert = "Impossible d'enregistrer « \(p.title) » : \(error.localizedDescription)" }
        if let i = projects.firstIndex(where: { $0.id == p.id }) { projects[i] = p } else { projects.insert(p, at: 0) }
    }

    func deleteProject(_ project: StoryProject) {
        try? projectStore.delete(project)
        projects.removeAll { $0.id == project.id }
    }

    /// Imports a file into the project's media; returns its media name.
    func importMedia(_ url: URL, into project: StoryProject) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { return try projectStore.importMedia(url, into: project) } catch {
            alert = "\(url.lastPathComponent) : \(error.localizedDescription)"
            return nil
        }
    }

    func storeImage(_ data: Data, into project: StoryProject) -> String? {
        do { return try projectStore.storeMedia(data, ext: "png", into: project) } catch {
            alert = error.localizedDescription
            return nil
        }
    }

    func mediaURL(_ name: String, in project: StoryProject) -> URL { projectStore.mediaURL(name, in: project) }

    /// Audio files picked in Files become episodes (of the story, or choices after `parent`).
    func addEpisodes(_ urls: [URL], to projectID: UUID, parent: UUID? = nil) {
        guard var p = project(projectID) else { return }
        var added: [StoryProject.Episode] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            for file in CreatorTools.files(in: [url]) where CreatorTools.audioExtensions.contains(file.pathExtension.lowercased()) {
                guard let name = importMedia(file, into: p) else { continue }
                added.append(.init(title: CreatorTools.episodeTitle(file), audio: name))
            }
        }
        if added.isEmpty { alert = "Choisis des fichiers audio (MP3, M4A, WAV, AIFF, FLAC…)."; return }
        if let parent { p.updateEpisode(parent) { $0.children += added } } else { p.episodes += added }
        save(p)
    }

    // MARK: Building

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

    /// Builds the story, then runs `body` with the pack (deleted afterwards unless `keep`).
    private func withBuilt(_ project: StoryProject, keep: Bool = false, _ body: @escaping (URL) async throws -> Void) {
        guard creatorBusy == nil else { return }
        if let problem = project.problems.first { alert = problem; return }
        creatorBusy = "Préparation"
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask(withName: "Création")
        Task {
            defer {
                creatorBusy = nil
                UIApplication.shared.isIdleTimerDisabled = false
                UIApplication.shared.endBackgroundTask(background)
            }
            do {
                let url = try await buildPack(project)
                defer { if !keep { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
                try await body(url)
            } catch {
                alert = "« \(project.title) » : \(error.localizedDescription)"
            }
        }
    }

    func listenProject(_ project: StoryProject) {
        withBuilt(project, keep: true) { [self] url in simulate(pack: url) }
    }

    func installProject(_ project: StoryProject) {
        guard device != nil else {
            alert = "Branche ta Lunii et choisis-la dans l'onglet « Ma Lunii » d'abord."
            return
        }
        withBuilt(project, keep: true) { [self] url in install([url]) }
    }

    /// Adds the story to the library, or replaces its previous version there.
    func publishToLibrary(_ project: StoryProject) {
        guard let lib = library else {
            alert = "Choisis d'abord le dossier de ta bibliothèque (onglet Bibliothèque)."
            return
        }
        let catalog = catalog
        withBuilt(project) { [self] url in
            try await Task.detached {
                if let old = lib.item(for: project.id) {
                    _ = try FileManager.default.replaceItemAt(lib.url(of: old), withItemAt: url)
                } else {
                    _ = try lib.add(url, catalog: catalog)
                }
                _ = lib.scan(catalog: catalog)
            }.value
            catalog.addThirdParty(uuid: project.id, title: project.title, description: project.description, thumbnail: nil)
            libraryImages = [:]
            reloadLibraryItems()
            notice = "« \(project.title) » est dans la bibliothèque."
        }
    }

    /// Builds the pack and opens the share sheet (AirDrop, Files, Messages…).
    func exportProject(_ project: StoryProject, then share: @escaping (URL) -> Void) {
        withBuilt(project, keep: true) { url in share(url) }
    }

    // MARK: Podcasts

    /// Downloads podcast episodes into a project (a new one when `project` is nil).
    func importPodcast(_ feed: PodcastFeed, from feedURL: URL, items: [PodcastFeed.Item], into project: StoryProject?) {
        guard creatorBusy == nil else { return }
        var p = project ?? {
            var p = StoryProject(title: feed.title.isEmpty ? "Podcast" : feed.title)
            p.description = StoryCatalog.stripHTML(feed.description)
            p.voiceIdentifier = SpeechVoice.defaultVoice?.id
            return p
        }()
        p.podcastFeed = feedURL
        if project == nil { save(p) }
        creatorBusy = "Téléchargement"
        tab = .creations
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask(withName: "Podcast")
        Task {
            defer {
                creatorBusy = nil
                UIApplication.shared.isIdleTimerDisabled = false
                UIApplication.shared.endBackgroundTask(background)
            }
            if p.cover == nil, let img = feed.imageURL, let file = try? await CreatorTools.download(img) {
                p.cover = importMedia(file, into: p)
                try? FileManager.default.removeItem(at: file)
            }
            var added: [StoryProject.Episode] = [], failed: [String] = []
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
                    failed.append("« \(item.title) » : \(error.localizedDescription)")
                }
            }
            var latest = self.project(p.id) ?? p
            latest.podcastFeed = feedURL
            if latest.cover == nil { latest.cover = p.cover }
            if feed.isSerial { latest.episodes.append(contentsOf: added) } else { latest.episodes.insert(contentsOf: added, at: 0) }
            save(latest)
            podcastImport = latest.id
            if !failed.isEmpty { alert = failed.joined(separator: "\n") }
        }
    }

    // MARK: Splitting

    /// Cuts an episode's audio into parts, each a new episode (the original's choices go to the last part).
    func split(_ episode: StoryProject.Episode, of projectID: UUID, into parts: [AudioSplitter.Part]) {
        guard creatorBusy == nil, let p = project(projectID), let audio = episode.audio, parts.count > 1 else { return }
        let source = projectStore.mediaURL(audio, in: p), store = projectStore
        creatorBusy = "Découpage"
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer { creatorBusy = nil; UIApplication.shared.isIdleTimerDisabled = false }
            var episodes: [StoryProject.Episode] = []
            do {
                for (i, part) in parts.enumerated() {
                    creatorBusy = "Partie \(i + 1) sur \(parts.count)"
                    let name = UUID().uuidString.lowercased() + ".mp3"
                    let out = store.mediaURL(name, in: p)
                    try await Task.detached { try AudioSplitter.extractAV(source, part: part, to: out) }.value
                    let base = episode.title.isEmpty ? "Partie" : episode.title
                    episodes.append(.init(title: part.title ?? "\(base) – \(i + 1)", audio: name))
                }
                episodes[episodes.count - 1].children = episode.children
                guard var latest = project(projectID) else { return }
                func replace(_ list: inout [StoryProject.Episode]) -> Bool {
                    if let i = list.firstIndex(where: { $0.id == episode.id }) {
                        list.replaceSubrange(i...i, with: episodes)
                        return true
                    }
                    for i in list.indices where replace(&list[i].children) { return true }
                    return false
                }
                _ = replace(&latest.episodes)
                save(latest)
                notice = "« \(episode.title) » découpé en \(parts.count) épisodes."
            } catch {
                alert = "Découpage : \(error.localizedDescription)"
            }
        }
    }

    // MARK: Pictures

    func projectCover(_ project: StoryProject) -> UIImage? {
        guard let c = project.cover else { return nil }
        return UIImage(contentsOfFile: mediaURL(c, in: project).path)
    }
}
