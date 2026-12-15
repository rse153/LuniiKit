import AppKit
import AVFoundation
import LuniiKit
import SwiftUI
import UniformTypeIdentifiers

/// "Mes créations": stories made from the user's own audio files.
struct CreatorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $model.selectedProjectID) {
                    ForEach(model.projects) { p in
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
                    Button { model.newProject() } label: { Label("Nouvelle histoire", systemImage: "plus") }
                        .buttonStyle(.borderless)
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
                        Text("Glisse ici des fichiers audio ou un dossier : chaque fichier devient un épisode, dans l'ordre des noms.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    ForEach($project.episodes) { $ep in
                        let i = project.episodes.firstIndex { $0.id == ep.id } ?? 0
                        EpisodeRow(project: project, episode: $ep, index: i, count: project.episodes.count) { action in
                            switch action {
                            case .up where i > 0: project.episodes.swapAt(i, i - 1)
                            case .down where i + 1 < project.episodes.count: project.episodes.swapAt(i, i + 1)
                            case .delete: project.episodes.remove(at: i)
                            default: break
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Épisodes (\(project.episodes.count))")
                        Spacer()
                        Button("Ajouter des fichiers audio…") { chooseAudio() }
                    }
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
        .onDisappear {
            MediaPreview.shared.stop()
            VoiceRecorder.shared.stopDiscarding()
            model.projectStore.pruneMedia(of: project)
        }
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

enum EpisodeAction { case up, down, delete }

struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    let project: StoryProject
    @Binding var episode: StoryProject.Episode
    let index: Int
    let count: Int
    let action: (EpisodeAction) -> Void
    private var preview: MediaPreview { MediaPreview.shared }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("\(index + 1)").font(.title3.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
            ImageWell(project: project, file: $episode.image, title: episode.title, subtitle: count > 1 ? "\(index + 1) / \(count)" : nil, width: 96)
            VStack(alignment: .leading, spacing: 6) {
                TextField("Titre", text: $episode.title, prompt: Text("Titre de l'épisode"))
                    .labelsHidden().textFieldStyle(.roundedBorder).font(.headline)
                HStack(spacing: 6) {
                    if let audio = episode.audio {
                        let key = "audio-\(episode.id)"
                        Button { toggle(key) { preview.play(model.projectStore.mediaURL(audio, in: project), key: key) } } label: {
                            Image(systemName: preview.playing == key ? "stop.fill" : "play.fill")
                        }
                        .buttonStyle(.borderless)
                        .help("Écouter le fichier")
                        Text(AudioInfo.describe(model.projectStore.mediaURL(audio, in: project))).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Label("Pas de son", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                    Button("Remplacer…") { replaceAudio() }.buttonStyle(.link).font(.caption)
                }
                AnnouncementControl(project: project, voice: $episode.announcement, text: episode.title, key: "ep-\(episode.id)")
            }
            Spacer()
            VStack(spacing: 4) {
                Button { action(.up) } label: { Image(systemName: "chevron.up") }.disabled(index == 0).help("Monter")
                Button { action(.down) } label: { Image(systemName: "chevron.down") }.disabled(index + 1 >= count).help("Descendre")
                Button { action(.delete) } label: { Image(systemName: "trash") }.help("Retirer l'épisode")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private func toggle(_ key: String, start: () -> Void) {
        if preview.playing == key { preview.stop() } else { start() }
    }

    private func replaceAudio() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        guard p.runModal() == .OK, let url = p.url, let name = model.importMedia(url, into: project) else { return }
        episode.audio = name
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
            guard let url = urls.first(where: { AppModel.imageExtensions.contains($0.pathExtension.lowercased()) }),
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
    }

    private func label(_ v: SpeechVoice.Voice) -> String {
        let q = v.quality >= 3 ? " (premium)" : v.quality == 2 ? " (améliorée)" : ""
        let region = Locale.current.localizedString(forIdentifier: v.language.replacingOccurrences(of: "-", with: "_")) ?? v.language
        return "\(v.name) — \(region)\(q)"
    }
}
