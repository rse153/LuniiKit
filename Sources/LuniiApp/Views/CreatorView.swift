import AppKit
import AVFoundation
import LuniiKit
import SwiftUI
import UniformTypeIdentifiers

/// "Mes créations": stories made from the user's own audio files.
struct CreatorView: View {
    @Environment(AppModel.self) private var model
    @State private var podcastSheet = false

    var body: some View {
        @Bindable var model = model
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $model.selectedProjectID) {
                    ForEach(model.projects.filter { model.filter.isEmpty || $0.title.localizedStandardContains(model.filter) }) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.title.isEmpty ? "Sans titre" : p.title).lineLimit(1)
                            Text("\(p.episodes.count) épisode\(p.episodes.count > 1 ? "s" : "")").font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(p.id)
                        .contextMenu {
                            Button("Supprimer…", role: .destructive) { confirmDelete(p) }
                        }
                    }
                }
                Divider()
                HStack {
                    Menu {
                        Button("Nouvelle histoire") { model.newProject() }
                        Button("Depuis un podcast…") { podcastSheet = true }
                    } label: { Label("Nouvelle histoire", systemImage: "plus") }
                        .menuStyle(.borderlessButton).fixedSize()
                    Spacer()
                }
                .padding(8)
            }
            .frame(minWidth: 180, idealWidth: 210, maxWidth: 280)

            Group {
                if let p = model.selectedProject {
                    ProjectEditor(project: p).id(p.id)
                } else {
                    ContentUnavailableView {
                        Label("Crée ta propre histoire", systemImage: "wand.and.stars")
                    } description: {
                        Text("Rassemble des fichiers audio (comptines, histoires enregistrées, livres audio…) en une histoire pour la Lunii : un écran titre, puis un épisode par fichier, qu'on choisit avec la molette.")
                    } actions: {
                        Button("Nouvelle histoire") { model.newProject() }.buttonStyle(.borderedProminent)
                        Button("Depuis un podcast…") { podcastSheet = true }
                    }
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if let step = model.creatorBusy {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Fabrication de l'histoire…").font(.headline)
                    Text(step).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .onAppear { if model.selectedProjectID == nil { model.selectedProjectID = model.projects.first?.id } }
        .sheet(isPresented: $podcastSheet) { PodcastSheet(project: nil) }
    }

    private func confirmDelete(_ p: StoryProject) {
        let a = NSAlert()
        a.messageText = "Supprimer « \(p.title) » ?"
        a.informativeText = "Le projet et ses fichiers importés seront supprimés. Les packs déjà ajoutés à la bibliothèque ou installés restent en place."
        a.addButton(withTitle: "Supprimer")
        a.addButton(withTitle: "Annuler")
        a.buttons[0].hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { model.deleteProject(p) }
    }
}

struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @State var project: StoryProject
    @State private var dropTargeted = false
    @State private var podcastSheet = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Histoire") {
                    TextField("Titre", text: $project.title)
                    TextField("Description", text: $project.description, axis: .vertical).lineLimit(2...4)
                    Toggle("Compatible mode nuit", isOn: $project.nightMode)
                    VoicePicker(selection: $project.voiceIdentifier)
                }
                Section {
                    HStack(alignment: .center, spacing: 16) {
                        ImageWell(project: project, file: $project.cover, title: project.title, subtitle: nil, width: 160)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Écran titre").font(.headline)
                            Text("La première chose que l'enfant voit et entend en choisissant l'histoire sur la Lunii.")
                                .font(.callout).foregroundStyle(.secondary)
                            AnnouncementControl(project: project, voice: $project.announcement, text: project.title, key: "cover")
                        }
                    }
                }
                Section {
                    if project.episodes.isEmpty {
                        Text("Glisse ici des fichiers audio ou un dossier : chaque fichier devient un épisode, dans l'ordre des noms. Tu peux aussi enregistrer au micro ou importer un podcast.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    EpisodeList(project: project, list: $project.episodes, depth: 0)
                } header: {
                    HStack {
                        Text("Épisodes (\(project.allEpisodes.count))")
                        Spacer()
                        if project.podcastFeed != nil {
                            Button("Nouveaux épisodes du podcast…") { podcastSheet = true }
                        }
                        Menu("Ajouter") {
                            Button("Des fichiers audio…") { chooseAudio() }
                            Button("Un épisode enregistré au micro") { recordNew() }
                            Button("Un dossier (un menu d'épisodes)") {
                                project.episodes.append(.init(title: "Nouveau dossier"))
                            }
                        }
                        .fixedSize()
                    }
                } footer: {
                    Text("Un épisode peut proposer des choix à la fin (« la forêt ou la mer ? ») : menu ⋯ › Ajouter un choix. Un dossier sans son ouvre directement sa liste.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                        .padding(6).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                model.addEpisodes(urls, to: project)
                if let p = model.selectedProject { project.episodes = p.episodes }
                return true
            } isTargeted: { dropTargeted = $0 }

            Divider()
            HStack {
                if let problem = project.problems.first {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).lineLimit(1)
                }
                Spacer()
                let ready = project.problems.isEmpty && model.creatorBusy == nil
                Button { model.listenProject(project) } label: { Label("Écouter", systemImage: "play.fill") }
                    .disabled(!ready)
                    .help("Écouter l'histoire comme sur la Lunii")
                Button("Exporter…") { model.exportProject(project) }
                    .disabled(!ready)
                    .help("Enregistrer un pack .zip (format STUdio) à partager")
                if model.device != nil {
                    Button("Installer sur la Lunii") { model.publishToLibrary(project, thenInstall: true) }.disabled(!ready)
                }
                let inLibrary = model.libraryItems.contains { $0.identity?.uuid == project.id }
                Button(inLibrary ? "Mettre à jour dans la bibliothèque" : "Ajouter à la bibliothèque") { model.publishToLibrary(project) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready)
            }
            .padding(10)
            .background(.bar)
        }
        .onChange(of: project) { _, p in model.save(p) }
        .onChange(of: model.podcastImport) { _, done in
            // A podcast download just finished for this story: take what it saved.
            if done?.project == project.id, let saved = model.selectedProject, saved.id == project.id { project = saved }
        }
        .onChange(of: model.selectedProject?.episodes) { _, eps in
            // Episodes added by the model (podcast update) while this editor is open.
            if let eps, eps != project.episodes, model.creatorBusy == nil { project.episodes = eps }
        }
        .sheet(isPresented: $podcastSheet) { PodcastSheet(project: project) }
        .onDisappear {
            MediaPreview.shared.stop()
            VoiceRecorder.shared.stopDiscarding()
            // Not while a download or a split is still adding files to the project.
            if model.creatorBusy == nil { model.projectStore.pruneMedia(of: project) }
        }
    }

    private func recordNew() {
        var e = StoryProject.Episode(title: "Épisode \(project.episodes.count + 1)")
        e.announcement = .synthesized
        project.episodes.append(e)
        let key = "rec-\(e.id)"
        Task { if let problem = await VoiceRecorder.shared.start(key: key) { model.alert = problem } }
    }

    private func chooseAudio() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.allowedContentTypes = [.audio, .folder]
        guard p.runModal() == .OK else { return }
        model.addEpisodes(p.urls, to: project)
        if let updated = model.selectedProject { project.episodes = updated.episodes }
    }
}

/// One level of episodes (the main list, or the choices after an episode), with its sub-levels.
struct EpisodeList: View {
    let project: StoryProject
    @Binding var list: [StoryProject.Episode]
    let depth: Int

    var body: some View {
        ForEach($list) { $ep in
            let i = list.firstIndex { $0.id == ep.id } ?? 0
            EpisodeRow(project: project, episode: $ep, index: i, count: list.count, depth: depth) { action in
                guard let i = list.firstIndex(where: { $0.id == ep.id }) else { return }
                switch action {
                case .up where i > 0: list.swapAt(i, i - 1)
                case .down where i + 1 < list.count: list.swapAt(i, i + 1)
                case .delete: list.remove(at: i)
                case .replace(let parts): list.replaceSubrange(i...i, with: parts)
                default: break
                }
            }
            if !ep.children.isEmpty {
                EpisodeList(project: project, list: $ep.children, depth: depth + 1)
            }
        }
    }
}

enum EpisodeAction { case up, down, delete, replace([StoryProject.Episode]) }

struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    let project: StoryProject
    @Binding var episode: StoryProject.Episode
    let index: Int
    let count: Int
    let depth: Int
    let action: (EpisodeAction) -> Void
    @State private var splitting = false
    private var preview: MediaPreview { MediaPreview.shared }
    private var recorder: VoiceRecorder { VoiceRecorder.shared }
    private var recordKey: String { "rec-\(episode.id)" }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if depth > 0 {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
                    .padding(.leading, CGFloat(depth - 1) * 28)
                    .help("Choix proposé après l'épisode au-dessus")
            }
            Text(depth > 0 ? "\(Character(UnicodeScalar(65 + index % 26)!))" : "\(index + 1)")
                .font(.title3.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
            ImageWell(project: project, file: $episode.image, title: episode.title, subtitle: count > 1 ? "\(index + 1) / \(count)" : nil,
                      width: depth > 0 ? 80 : 96)
            VStack(alignment: .leading, spacing: 6) {
                TextField("Titre", text: $episode.title, prompt: Text("Titre de l'épisode"))
                    .labelsHidden().textFieldStyle(.roundedBorder).font(.headline)
                audioLine
                AnnouncementControl(project: project, voice: $episode.announcement, text: episode.title, key: "ep-\(episode.id)")
            }
            Spacer()
            VStack(spacing: 4) {
                Button { action(.up) } label: { Image(systemName: "chevron.up") }.disabled(index == 0).help("Monter")
                Button { action(.down) } label: { Image(systemName: "chevron.down") }.disabled(index + 1 >= count).help("Descendre")
                Menu {
                    Button("Ajouter un choix : fichiers audio…") { addChoices() }
                    Button("Ajouter un choix vide") { episode.children.append(.init(title: "Choix \(episode.children.count + 1)")) }
                    Divider()
                    Button("Enregistrer le son au micro") { startRecording() }
                    Button("Remplacer le son…") { replaceAudio() }
                    if episode.audio != nil {
                        Button("Découper en plusieurs épisodes…") { splitting = true }
                        Button("Retirer le son (en faire un dossier)") { episode.audio = nil }
                    }
                    Divider()
                    Button("Retirer l'épisode", role: .destructive) { action(.delete) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $splitting) {
            SplitSheet(project: project, episode: episode) { parts in action(.replace(parts)) }
        }
    }

    @ViewBuilder private var audioLine: some View {
        HStack(spacing: 6) {
            if recorder.recordingKey == recordKey {
                Image(systemName: "record.circle").foregroundStyle(.red).symbolEffect(.pulse, isActive: !recorder.paused)
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(clock(recorder.elapsed)).font(.callout.monospacedDigit())
                }
                Button(recorder.paused ? "Reprendre" : "Pause") { recorder.togglePause() }
                Button("Terminer") { stopRecording() }.buttonStyle(.borderedProminent).tint(.red)
                Button("Annuler") { recorder.stopDiscarding() }.buttonStyle(.link)
            } else if let audio = episode.audio {
                let key = "audio-\(episode.id)"
                Button {
                    if preview.playing == key { preview.stop() } else { preview.play(model.projectStore.mediaURL(audio, in: project), key: key) }
                } label: { Image(systemName: preview.playing == key ? "stop.fill" : "play.fill") }
                    .buttonStyle(.borderless)
                    .help("Écouter le son de l'épisode")
                Text(AudioInfo.describe(model.projectStore.mediaURL(audio, in: project))).font(.caption).foregroundStyle(.secondary)
            } else if episode.children.isEmpty {
                Label("Pas de son", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                Button("Enregistrer au micro") { startRecording() }.buttonStyle(.link).font(.caption)
                Button("Choisir un fichier…") { replaceAudio() }.buttonStyle(.link).font(.caption)
            } else {
                Label("Dossier : OK ouvre ses \(episode.children.count) choix", systemImage: "folder").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }

    private func startRecording() {
        preview.stop()
        Task { if let problem = await recorder.start(key: recordKey) { model.alert = problem } }
    }

    private func stopRecording() {
        guard let url = recorder.stop() else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        if let name = model.importMedia(url, into: project) { episode.audio = name }
    }

    private func replaceAudio() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        guard p.runModal() == .OK, let url = p.url, let name = model.importMedia(url, into: project) else { return }
        episode.audio = name
    }

    private func addChoices() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.allowedContentTypes = [.audio, .folder]
        guard p.runModal() == .OK else { return }
        for url in CreatorTools.files(in: p.urls) where CreatorTools.audioExtensions.contains(url.pathExtension.lowercased()) {
            if let name = model.importMedia(url, into: project) {
                episode.children.append(.init(title: CreatorTools.episodeTitle(url), audio: name))
            }
        }
    }
}

/// Cuts a long episode: at its chapters, at its silences, or every N minutes.
struct SplitSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: StoryProject
    let episode: StoryProject.Episode
    let apply: ([StoryProject.Episode]) -> Void

    enum Mode: Hashable { case chapters, silences, every }
    @State private var probe: AudioSplitter.Probe?
    @State private var silences: [(start: TimeInterval, end: TimeInterval)] = []
    @State private var analyzing = true
    @State private var failure: String?
    @State private var mode: Mode = .every
    @State private var minutes = 10

    private var parts: [AudioSplitter.Part] {
        guard let d = probe?.duration else { return [] }
        switch mode {
        case .chapters: return probe?.chapters ?? []
        case .silences: return AudioSplitter.planAtSilences(duration: d, silences: silences, minPart: 120)
        case .every: return AudioSplitter.planEvery(TimeInterval(minutes * 60), duration: d, silences: silences)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Découper « \(episode.title) »").font(.title2.bold())
            if analyzing {
                HStack { ProgressView().controlSize(.small); Text("Analyse du fichier (chapitres, silences)…") }
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if let d = probe?.duration {
                Text("Durée : \(d.storyDuration) · \(probe?.chapters.count ?? 0) chapitre(s) dans le fichier · \(silences.count) silence(s) repéré(s)")
                    .foregroundStyle(.secondary)
                Picker("Découper", selection: $mode) {
                    if (probe?.chapters.count ?? 0) > 1 { Text("Aux chapitres du fichier").tag(Mode.chapters) }
                    Text("Aux silences (parties d'au moins 2 min)").tag(Mode.silences)
                    HStack {
                        Text("Toutes les")
                        Stepper("\(minutes) min", value: $minutes, in: 2...60)
                        Text("(au silence le plus proche)").foregroundStyle(.secondary)
                    }.tag(Mode.every)
                }
                .pickerStyle(.radioGroup)
                List(Array(parts.enumerated()), id: \.offset) { i, p in
                    HStack {
                        Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                        Text(p.title ?? "\(episode.title) – \(i + 1)").lineLimit(1)
                        Spacer()
                        Text("\(clock(p.start)) → \(clock(p.end))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 160)
            }
            HStack {
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Découper en \(parts.count) épisodes") {
                    model.split(episode, of: project, into: parts) { apply($0) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parts.count < 2)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            guard let audio = episode.audio else { return }
            let url = model.projectStore.mediaURL(audio, in: project)
            do {
                let (p, s) = try await Task.detached { (try AudioSplitter.probe(url), try AudioSplitter.silences(url)) }.value
                probe = p
                silences = s
                if p.chapters.count > 1 { mode = .chapters }
                if p.duration == nil { failure = "Durée du fichier illisible." }
            } catch {
                failure = error.localizedDescription
            }
            analyzing = false
        }
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Imports a podcast's episodes: into a new story or an existing one (only episodes it doesn't have yet).
struct PodcastSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The story to add to (its podcast is loaded right away), or nil to choose.
    let project: StoryProject?
    /// A podcast picked in the catalog.
    var link: URL?
    var title: String?

    @State private var address = ""
    @State private var feed: PodcastFeed?
    @State private var feedURL: URL?
    @State private var chosen = Set<String>()
    @State private var loading = false
    @State private var failure: String?
    /// nil: a new story.
    @State private var destination: UUID?

    private var target: StoryProject? { project ?? model.projects.first { $0.id == destination } }
    private var known: Set<String> { Set(target?.allEpisodes.compactMap(\.source) ?? []) }
    private var items: [PodcastFeed.Item] { (feed?.items ?? []).filter { !known.contains($0.guid) } }
    private var preview: MediaPreview { MediaPreview.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(project != nil ? "Nouveaux épisodes du podcast" : (title ?? "Créer une histoire depuis un podcast")).font(.title2.bold())
            if project == nil && link == nil {
                HStack {
                    TextField("Lien du podcast : page radiofrance.fr, Apple Podcasts ou flux RSS", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { load() }
                    Button("Charger") { load() }.disabled(address.isEmpty || loading)
                }
            }
            if loading { HStack { ProgressView().controlSize(.small); Text("Lecture du podcast…") } }
            if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let feed {
                if !feed.description.isEmpty {
                    Text(StoryCatalog.stripHTML(feed.description)).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                }
                HStack {
                    if feed.isSerial { Label("Série : épisodes dans l'ordre", systemImage: "list.number").font(.callout) }
                    Spacer()
                    Text("\(chosen.count) sur \(items.count) épisode(s)").foregroundStyle(.secondary)
                    Button("Tout") { chosen = Set(items.map(\.guid)) }.buttonStyle(.link)
                    Button("Aucun") { chosen = [] }.buttonStyle(.link)
                }
                if items.isEmpty { Text(known.isEmpty ? "Aucun épisode." : "Aucun nouvel épisode : l'histoire les a déjà tous.").foregroundStyle(.secondary) }
                List(items) { item in
                    HStack {
                        Toggle(isOn: Binding(get: { chosen.contains(item.guid) }, set: { if $0 { chosen.insert(item.guid) } else { chosen.remove(item.guid) } })) {
                            HStack(spacing: 6) {
                                Text(feed.isSerial ? feed.menuTitle(item) : item.title).lineLimit(1)
                                if item.isPromo { Text("annonce").font(.caption).padding(.horizontal, 5).background(.orange.opacity(0.25), in: Capsule()) }
                            }
                        }
                        Spacer()
                        if let d = item.duration { Text(d.storyDuration).foregroundStyle(.secondary) }
                        if let date = item.date { Text(date, format: .dateTime.day().month(.abbreviated).year()).foregroundStyle(.secondary) }
                        Button {
                            if preview.playing == item.guid { preview.stop() } else { preview.stream(item.audioURL, key: item.guid) }
                        } label: { Image(systemName: preview.playing == item.guid ? "stop.fill" : "play.fill") }
                            .buttonStyle(.borderless)
                            .help("Écouter un aperçu (sans télécharger)")
                    }
                }
                .frame(minHeight: 280)
            }
            HStack {
                if project == nil && feed != nil {
                    Picker("Ajouter à", selection: $destination) {
                        Text("Une nouvelle histoire").tag(UUID?.none)
                        if !model.projects.isEmpty {
                            Divider()
                            ForEach(model.projects) { Text($0.title).tag(Optional($0.id)) }
                        }
                    }
                    .fixedSize()
                    .onChange(of: destination) { _, _ in resetChoice() }
                }
                Spacer()
                Text("Pour un usage personnel : les épisodes restent à leurs auteurs.").font(.caption).foregroundStyle(.secondary)
                Button("Annuler") { preview.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(target == nil ? "Créer l'histoire" : "Ajouter \(chosen.count) épisode(s)") {
                    guard let feed, let feedURL else { return }
                    preview.stop()
                    model.importPodcast(feed, from: feedURL, items: items.filter { chosen.contains($0.guid) }, into: target)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(feed == nil || chosen.isEmpty || model.creatorBusy != nil)
            }
        }
        .padding(20)
        .frame(width: 680)
        .task {
            if let url = project?.podcastFeed ?? link { await fetch(url) }
        }
    }

    private func load() {
        do { let url = try CreatorTools.podcastLink(address); Task { await fetch(url) } } catch { failure = error.localizedDescription }
    }

    private func fetch(_ url: URL) async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let (f, keep) = try await PodcastFeed.load(url)
            feed = f
            feedURL = keep
            // The story the podcast already feeds, if any.
            if project == nil { destination = model.projects.first { $0.podcastFeed == keep }?.id }
            resetChoice()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// A series: from its first episode (up to 30). Otherwise: the 10 latest.
    private func resetChoice() {
        guard let feed else { return }
        chosen = Set(items.filter { !$0.isPromo }.prefix(feed.isSerial ? 30 : 10).map(\.guid))
    }
}

/// Duration of an audio file, read once.
enum AudioInfo {
    @MainActor private static var cache: [URL: String] = [:]
    @MainActor static func describe(_ url: URL) -> String {
        if let c = cache[url] { return c }
        var text = url.pathExtension.uppercased()
        if let player = try? AVAudioPlayer(contentsOf: url), player.duration > 0 {
            text = player.duration.storyDuration == "0 min" ? "\(Int(player.duration)) s" : player.duration.storyDuration
        }
        cache[url] = text
        return text
    }
}

/// An image the user picks or drops, shown as the device will show it; empty: the generated title card.
struct ImageWell: View {
    @Environment(AppModel.self) private var model
    let project: StoryProject
    @Binding var file: String?
    let title: String
    let subtitle: String?
    let width: CGFloat
    @State private var targeted = false

    var body: some View {
        let image: NSImage? = {
            if let f = file { return NSImage(contentsOf: model.projectStore.mediaURL(f, in: project)) }
            return (try? StoryArt.titleCard(title, subtitle: subtitle)).flatMap(NSImage.init(data:))
        }()
        ZStack(alignment: .bottomTrailing) {
            Color.black
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: width, height: width * 3 / 4).clipped()
                    .grayscale(1)
            }
            Menu {
                Button("Choisir une image…") { choose() }
                if file != nil { Button("Utiliser le titre écrit") { file = nil } }
            } label: { Image(systemName: "photo.badge.plus") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .padding(4)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                .padding(4)
        }
        .frame(width: width, height: width * 3 / 4)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: targeted ? 3 : 1))
        .help("L'image de l'écran (en niveaux de gris sur la Lunii). Glisse une image ici, ou laisse le titre écrit.")
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { CreatorTools.imageExtensions.contains($0.pathExtension.lowercased()) }),
                  let name = model.importMedia(url, into: project) else { return false }
            file = name
            return true
        } isTargeted: { targeted = $0 }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        guard p.runModal() == .OK, let url = p.url, let name = model.importMedia(url, into: project) else { return }
        file = name
    }
}

/// Where a title announcement comes from: the system voice, a file, or a microphone recording.
struct AnnouncementControl: View {
    @Environment(AppModel.self) private var model
    let project: StoryProject
    @Binding var voice: StoryProject.Voice
    let text: String
    let key: String
    private var preview: MediaPreview { MediaPreview.shared }
    private var recorder: VoiceRecorder { VoiceRecorder.shared }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "megaphone").foregroundStyle(.secondary).help("Annonce du titre")
            if recorder.recordingKey == key {
                Button { stopRecording() } label: { Label("Arrêter l'enregistrement", systemImage: "stop.circle.fill") }
                    .foregroundStyle(.red)
                Text("Parle maintenant…").font(.caption).foregroundStyle(.red)
            } else {
                Button { listen() } label: { Image(systemName: preview.playing == key ? "stop.fill" : "play.fill") }
                    .buttonStyle(.borderless)
                    .help("Écouter l'annonce")
                Menu {
                    Button("Voix de synthèse (lit le titre)") { voice = .synthesized }
                    Button("Enregistrer au micro…") { startRecording() }
                    Button("Choisir un fichier audio…") { chooseFile() }
                } label: {
                    switch voice {
                    case .synthesized: Text("Voix de synthèse")
                    case .file: Text("Ma voix / mon fichier")
                    }
                }
                .fixedSize()
            }
        }
        .font(.callout)
    }

    private func listen() {
        if preview.playing == key { preview.stop(); return }
        switch voice {
        case .synthesized: preview.speak(text.isEmpty ? "Sans titre" : text, voice: project.voiceIdentifier, key: key)
        case .file(let f): preview.play(model.projectStore.mediaURL(f, in: project), key: key)
        }
    }

    private func startRecording() {
        preview.stop()
        Task {
            if let problem = await recorder.start(key: key) { model.alert = problem }
        }
    }

    private func stopRecording() {
        guard let url = recorder.stop() else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        if let name = model.importMedia(url, into: project) { voice = .file(name) }
    }

    private func chooseFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        guard p.runModal() == .OK, let url = p.url, let name = model.importMedia(url, into: project) else { return }
        voice = .file(name)
    }
}

struct VoicePicker: View {
    @Binding var selection: String?
    private let voices = SpeechVoice.voices()

    var body: some View {
        let french = voices.filter { $0.language.hasPrefix("fr") }
        let others = voices.filter { !$0.language.hasPrefix("fr") }
        Picker("Voix de synthèse", selection: Binding(get: { selection ?? SpeechVoice.defaultVoice?.id ?? "" }, set: { selection = $0 })) {
            Section("Français") { ForEach(french) { Text(label($0)).tag($0.id) } }
            Section("Autres langues") { ForEach(others) { Text(label($0)).tag($0.id) } }
        }
        .help("La voix qui lit les titres quand tu ne les enregistres pas toi-même. Pour le basque, enregistre-les au micro.")
        if !french.contains(where: { $0.quality >= 2 }) {
            HStack {
                Text("Les voix installées sont basiques. Télécharge une voix « premium » (Audrey, Thomas…) dans Réglages › Accessibilité › Contenu énoncé › Voix du système › Gérer les voix, puis relance l'app.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Ouvrir les Réglages") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
                }.controlSize(.small)
            }
        }
    }

    private func label(_ v: SpeechVoice.Voice) -> String {
        let q = v.quality >= 3 ? " (premium)" : v.quality == 2 ? " (améliorée)" : ""
        let region = Locale.current.localizedString(forIdentifier: v.language.replacingOccurrences(of: "-", with: "_")) ?? v.language
        return "\(v.name) — \(region)\(q)"
    }
}
