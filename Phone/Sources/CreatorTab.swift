import AVFoundation
import LuniiKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// An episode anywhere in a project's tree, for navigation.
struct EpisodeRef: Hashable {
    let project: UUID
    let episode: UUID
}

/// "Mes créations": stories made from the user's own sounds, recordings or podcasts.
struct CreatorTab: View {
    @Environment(PhoneModel.self) private var model
    @State private var path: [UUID] = []
    @State private var pendingDelete: StoryProject?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if model.projects.isEmpty {
                    ContentUnavailableView {
                        Label("Crée ta propre histoire", systemImage: "wand.and.stars")
                    } description: {
                        Text("Rassemble des sons (comptines, histoires enregistrées au micro, épisodes de podcast…) en une histoire pour la Lunii : un écran titre, puis un épisode par son, qu'on choisit avec la molette.")
                    } actions: {
                        Button("Nouvelle histoire") { path.append(model.newProject().id) }.buttonStyle(.borderedProminent)
                        Button("Depuis un podcast") { model.tab = .podcasts }
                    }
                }
                ForEach(model.projects) { p in
                    NavigationLink(value: p.id) {
                        HStack(spacing: 12) {
                            Cover(image: model.projectCover(p))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.title.isEmpty ? "Sans titre" : p.title).lineLimit(2)
                                Text(summary(p)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { pendingDelete = p } label: { Label("Supprimer", systemImage: "trash") }
                    }
                }
            }
            .navigationTitle("Mes créations")
            .navigationDestination(for: UUID.self) { ProjectEditor(id: $0) }
            .navigationDestination(for: EpisodeRef.self) { EpisodeEditor(ref: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { path.append(model.newProject().id) } label: { Label("Nouvelle histoire", systemImage: "plus") }
                        Button { model.tab = .podcasts } label: { Label("Depuis un podcast", systemImage: "antenna.radiowaves.left.and.right") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .confirmationDialog(pendingDelete.map { "Supprimer « \($0.title) » ?" } ?? "",
                                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    if let p = pendingDelete { model.deleteProject(p) }
                    pendingDelete = nil
                }
            } message: {
                Text("Ses sons et ses images sont effacés de l'iPhone. Les packs déjà installés ou rangés dans la bibliothèque restent.")
            }
        }
        .overlay { if let busy = model.creatorBusy { BusyOverlay(text: busy) } }
        .onChange(of: model.podcastImport) { _, id in
            // A podcast download just filled a story: show it.
            if let id, path.last != id { path = [id] }
        }
    }

    private func summary(_ p: StoryProject) -> String {
        let n = p.allEpisodes.count
        var s = n == 1 ? "1 épisode" : "\(n) épisodes"
        if p.podcastFeed != nil { s += " · podcast" }
        return s + " · " + p.modified.formatted(.relative(presentation: .named))
    }
}

struct BusyOverlay: View {
    let text: String
    var body: some View {
        ZStack {
            Color.black.opacity(0.3).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(text).multilineTextAlignment(.center).lineLimit(3)
                Text("Garde l'app ouverte.").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

// MARK: Project

struct ProjectEditor: View {
    @Environment(PhoneModel.self) private var model
    let id: UUID
    @State private var addingAudio = false
    @State private var recording = false
    @State private var podcast = false
    @State private var shared: SharedFile?

    private var project: Binding<StoryProject> {
        Binding(get: { model.project(id) ?? StoryProject(title: "") }, set: { model.save($0) })
    }

    var body: some View {
        if let p = model.project(id) {
            Form {
                Section("Histoire") {
                    TextField("Titre", text: project.title)
                    TextField("Description (facultatif)", text: project.description, axis: .vertical).lineLimit(1...4)
                    Toggle("Mode nuit (enchaîne les épisodes)", isOn: project.nightMode)
                    VoicePicker(selection: project.voiceIdentifier)
                }
                Section {
                    ImageRow(project: p, file: project.cover, title: p.title, subtitle: nil)
                    AnnouncementRow(project: p, voice: project.announcement, text: p.title, key: "cover")
                } header: {
                    Text("Écran titre")
                } footer: {
                    Text("Sans image, la Lunii affiche le titre écrit. L'annonce est lue quand on arrive sur l'histoire.")
                }
                Section {
                    EpisodeList(projectID: id, parent: nil, episodes: p.episodes)
                    Menu {
                        Button { addingAudio = true } label: { Label("Fichiers audio…", systemImage: "music.note") }
                        Button { recording = true } label: { Label("Enregistrer au micro", systemImage: "mic") }
                        Button {
                            var q = p
                            q.episodes.append(.init(title: "Nouveau dossier"))
                            model.save(q)
                        } label: { Label("Dossier (des choix sans son)", systemImage: "folder") }
                    } label: {
                        Label("Ajouter des épisodes", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Épisodes")
                } footer: {
                    Text("Touche un épisode pour changer son titre, son image, son son, ou ajouter des choix (« la forêt ou la mer ? »). Maintiens-le pour le déplacer.")
                }
                Section {
                    Button { model.listenProject(p) } label: { Label("Écouter comme sur la Lunii", systemImage: "play.circle") }
                    Button { model.installProject(p) } label: { Label("Installer sur la Lunii", systemImage: "square.and.arrow.down") }
                    Button { model.publishToLibrary(p) } label: {
                        Label(model.library?.item(for: p.id) != nil ? "Mettre à jour dans la bibliothèque" : "Ajouter à la bibliothèque", systemImage: "books.vertical")
                    }
                    Button { model.exportProject(p) { shared = SharedFile(url: $0) } } label: { Label("Partager le pack…", systemImage: "square.and.arrow.up") }
                    if p.podcastFeed != nil {
                        Button { podcast = true } label: { Label("Nouveaux épisodes du podcast…", systemImage: "antenna.radiowaves.left.and.right") }
                    }
                } footer: {
                    if let problem = p.problems.first { Text(problem).foregroundStyle(.orange) }
                }
            }
            .navigationTitle(p.title.isEmpty ? "Sans titre" : p.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { EditButton() }
            .fileImporter(isPresented: $addingAudio, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.addEpisodes(urls, to: id) }
            }
            .sheet(isPresented: $recording) {
                RecorderSheet(title: "Nouvel épisode") { url in
                    var q = model.project(id) ?? p
                    if let name = model.importMedia(url, into: q) {
                        q.episodes.append(.init(title: "Enregistrement \(q.allEpisodes.count + 1)", audio: name))
                        model.save(q)
                    }
                }
            }
            .sheet(isPresented: $podcast) { PodcastSheet(project: p) }
            .sheet(item: $shared) { ShareSheet(items: [$0.url]) }
            .onDisappear {
                if model.creatorBusy == nil, let p = model.project(id) { model.projectStore.pruneMedia(of: p) }
            }
        } else {
            ContentUnavailableView("Histoire supprimée", systemImage: "trash")
        }
    }
}

/// A list of episodes (the story's, or the choices after an episode), reorderable.
struct EpisodeList: View {
    @Environment(PhoneModel.self) private var model
    let projectID: UUID
    let parent: UUID?
    let episodes: [StoryProject.Episode]

    var body: some View {
        ForEach(Array(episodes.enumerated()), id: \.element.id) { i, e in
            NavigationLink(value: EpisodeRef(project: projectID, episode: e.id)) {
                HStack(spacing: 10) {
                    Text(parent == nil ? "\(i + 1)" : String(UnicodeScalar(UInt8(65 + i % 26))))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title.isEmpty ? "Sans titre" : e.title).lineLimit(2)
                        HStack(spacing: 6) {
                            if e.audio == nil { Label(e.children.isEmpty ? "Ni son ni choix" : "Dossier", systemImage: e.children.isEmpty ? "exclamationmark.triangle" : "folder") }
                            if !e.children.isEmpty { Label("\(e.children.count) choix", systemImage: "arrow.triangle.branch") }
                            if case .file = e.announcement { Image(systemName: "mic") }
                            if e.image != nil { Image(systemName: "photo") }
                        }
                        .font(.caption).foregroundStyle(e.audio == nil && e.children.isEmpty ? .orange : .secondary)
                    }
                }
            }
        }
        .onMove { from, to in change { $0.move(fromOffsets: from, toOffset: to) } }
        .onDelete { offsets in change { $0.remove(atOffsets: offsets) } }
    }

    private func change(_ body: (inout [StoryProject.Episode]) -> Void) {
        guard var p = model.project(projectID) else { return }
        if let parent { p.updateEpisode(parent) { body(&$0.children) } } else { body(&p.episodes) }
        model.save(p)
    }
}

// MARK: Episode

struct EpisodeEditor: View {
    @Environment(PhoneModel.self) private var model
    let ref: EpisodeRef
    @State private var replacing = false
    @State private var addingChoices = false
    @State private var recording: RecordTarget?
    @State private var splitting = false

    enum RecordTarget: Identifiable { case audio, choice; var id: Self { self } }

    private var preview: MediaPreview { MediaPreview.shared }

    private var episode: Binding<StoryProject.Episode> {
        Binding(get: { model.project(ref.project)?.allEpisodes.first { $0.id == ref.episode } ?? .init(title: "") },
                set: { new in
                    guard var p = model.project(ref.project) else { return }
                    p.updateEpisode(ref.episode) { $0 = new }
                    model.save(p)
                })
    }

    var body: some View {
        if let p = model.project(ref.project), let e = p.allEpisodes.first(where: { $0.id == ref.episode }) {
            Form {
                Section {
                    TextField("Titre", text: episode.title)
                    ImageRow(project: p, file: episode.image, title: e.title, subtitle: nil)
                    AnnouncementRow(project: p, voice: episode.announcement, text: e.title, key: "ann-\(e.id)")
                } footer: {
                    Text("L'écran et l'annonce du menu, quand on tourne la molette jusqu'à cet épisode.")
                }
                Section("Son") {
                    if let audio = e.audio {
                        let url = model.mediaURL(audio, in: p)
                        HStack {
                            Button {
                                if preview.playing == audio { preview.stop() } else { preview.play(url, key: audio) }
                            } label: {
                                Label(preview.playing == audio ? "Arrêter" : "Écouter", systemImage: preview.playing == audio ? "stop.fill" : "play.fill")
                            }
                            Spacer()
                            Text(AudioInfo.describe(url)).foregroundStyle(.secondary)
                        }
                        Button { splitting = true } label: { Label("Découper en plusieurs épisodes…", systemImage: "scissors") }
                        Button { replacing = true } label: { Label("Remplacer par un fichier…", systemImage: "arrow.triangle.2.circlepath") }
                        Button { recording = .audio } label: { Label("Remplacer par un enregistrement…", systemImage: "mic") }
                        Button(role: .destructive) { episode.wrappedValue.audio = nil } label: { Label("Retirer le son (dossier)", systemImage: "speaker.slash") }
                    } else {
                        Button { replacing = true } label: { Label("Choisir un fichier audio…", systemImage: "music.note") }
                        Button { recording = .audio } label: { Label("Enregistrer au micro", systemImage: "mic") }
                        Text("Sans son, l'épisode est un dossier : OK ouvre directement ses choix.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    EpisodeList(projectID: ref.project, parent: ref.episode, episodes: e.children)
                    Menu {
                        Button { addingChoices = true } label: { Label("Fichiers audio…", systemImage: "music.note") }
                        Button { recording = .choice } label: { Label("Enregistrer au micro", systemImage: "mic") }
                        Button {
                            episode.wrappedValue.children.append(.init(title: "Nouveau choix"))
                        } label: { Label("Dossier", systemImage: "folder") }
                    } label: {
                        Label("Ajouter des choix", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Choix après l'épisode")
                } footer: {
                    Text(e.children.isEmpty
                         ? "Sans choix, la Lunii passe à l'épisode suivant à la fin."
                         : "À la fin de l'épisode, l'enfant choisit avec la molette.")
                }
            }
            .navigationTitle(e.title.isEmpty ? "Épisode" : e.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { EditButton() }
            .fileImporter(isPresented: $replacing, allowedContentTypes: [.audio]) { result in
                if case .success(let url) = result, let name = model.importMedia(url, into: p) { episode.wrappedValue.audio = name }
            }
            .fileImporter(isPresented: $addingChoices, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.addEpisodes(urls, to: ref.project, parent: ref.episode) }
            }
            .sheet(item: $recording) { target in
                RecorderSheet(title: target == .audio ? e.title : "Nouveau choix") { url in
                    guard let name = model.importMedia(url, into: p) else { return }
                    if target == .audio {
                        episode.wrappedValue.audio = name
                    } else {
                        episode.wrappedValue.children.append(.init(title: "Choix \(e.children.count + 1)", audio: name))
                    }
                }
            }
            .sheet(isPresented: $splitting) { SplitSheet(project: p, episode: e) }
        } else {
            ContentUnavailableView("Épisode supprimé", systemImage: "trash")
        }
    }
}

// MARK: Pieces

/// The screen image: a picture from Photos or Files (shown in grays like on the Lunii), or the title card.
struct ImageRow: View {
    @Environment(PhoneModel.self) private var model
    let project: StoryProject
    @Binding var file: String?
    let title: String
    let subtitle: String?
    @State private var photo: PhotosPickerItem?
    @State private var choosingFile = false

    var body: some View {
        HStack(spacing: 14) {
            let image: UIImage? = {
                if let f = file { return UIImage(contentsOfFile: model.mediaURL(f, in: project).path) }
                return (try? StoryArt.titleCard(title.isEmpty ? "Sans titre" : title, subtitle: subtitle)).flatMap(UIImage.init(data:))
            }()
            Color.black.frame(width: 120, height: 90)
                .overlay { if let image { Image(uiImage: image).resizable().scaledToFill().grayscale(1) } }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 8) {
                PhotosPicker(selection: $photo, matching: .images) { Label("Photo…", systemImage: "photo") }
                Button { choosingFile = true } label: { Label("Fichier…", systemImage: "folder") }
                if file != nil {
                    Button(role: .destructive) { file = nil } label: { Label("Titre écrit", systemImage: "textformat") }
                }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let png = UIImage(data: data)?.pngData(), let name = model.storeImage(png, into: project) {
                    file = name
                }
                photo = nil
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result, let name = model.importMedia(url, into: project) { file = name }
        }
    }
}

/// Where a title announcement comes from: the system voice, a recording, or a file.
struct AnnouncementRow: View {
    @Environment(PhoneModel.self) private var model
    let project: StoryProject
    @Binding var voice: StoryProject.Voice
    let text: String
    let key: String
    @State private var recording = false
    @State private var choosingFile = false
    private var preview: MediaPreview { MediaPreview.shared }

    var body: some View {
        HStack {
            Button { listen() } label: {
                Label(preview.playing == key ? "Arrêter" : "Annonce", systemImage: preview.playing == key ? "stop.fill" : "megaphone")
            }
            .buttonStyle(.borderless)
            Spacer()
            Menu {
                Button { voice = .synthesized } label: { Label("Voix de synthèse (lit le titre)", systemImage: "waveform") }
                Button { recording = true } label: { Label("Enregistrer ma voix…", systemImage: "mic") }
                Button { choosingFile = true } label: { Label("Fichier audio…", systemImage: "folder") }
            } label: {
                switch voice {
                case .synthesized: Text("Voix de synthèse")
                case .file: Text("Ma voix")
                }
            }
        }
        .sheet(isPresented: $recording) {
            RecorderSheet(title: "Annonce : « \(text) »") { url in
                if let name = model.importMedia(url, into: project) { voice = .file(name) }
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result, let name = model.importMedia(url, into: project) { voice = .file(name) }
        }
    }

    private func listen() {
        if preview.playing == key { preview.stop(); return }
        switch voice {
        case .synthesized: preview.speak(text.isEmpty ? "Sans titre" : text, voice: project.voiceIdentifier, key: key)
        case .file(let f): preview.play(model.mediaURL(f, in: project), key: key)
        }
    }
}

struct VoicePicker: View {
    @Binding var selection: String?
    private let voices = SpeechVoice.voices(language: "fr")

    var body: some View {
        Picker("Voix des titres", selection: Binding(get: { selection ?? SpeechVoice.defaultVoice?.id ?? "" }, set: { selection = $0 })) {
            ForEach(voices) { v in
                Text(v.name + (v.quality >= 3 ? " (premium)" : v.quality == 2 ? " (améliorée)" : "")).tag(v.id)
            }
        }
        if !voices.contains(where: { $0.quality >= 2 }) {
            Text("Pour une voix plus naturelle, télécharge une voix française « premium » dans Réglages › Accessibilité › Contenu énoncé › Voix, ou enregistre les titres avec ta voix.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// Records from the microphone; `done` gets the WAV file (deleted afterwards).
struct RecorderSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let title: String
    let done: (URL) -> Void
    @State private var started = false
    @State private var failure: String?
    private var recorder: VoiceRecorder { VoiceRecorder.shared }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Text(title).font(.headline).multilineTextAlignment(.center)
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Text(Duration.seconds(recorder.elapsed).formatted(.time(pattern: .minuteSecond)))
                        .font(.system(size: 56, weight: .light).monospacedDigit())
                }
                if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if recorder.recordingKey == "sheet" {
                    HStack(spacing: 40) {
                        Button { recorder.togglePause() } label: {
                            Image(systemName: recorder.paused ? "record.circle" : "pause.circle.fill").font(.system(size: 64))
                        }
                        Button {
                            if let url = recorder.stop() {
                                done(url)
                                try? FileManager.default.removeItem(at: url)
                            }
                            dismiss()
                        } label: {
                            Image(systemName: "stop.circle.fill").font(.system(size: 64)).foregroundStyle(.red)
                        }
                    }
                    Text(recorder.paused ? "En pause" : "J'écoute…").foregroundStyle(recorder.paused ? Color.secondary : Color.red)
                } else {
                    Button {
                        Task {
                            failure = await recorder.start(key: "sheet")
                            started = failure == nil
                        }
                    } label: {
                        Image(systemName: "mic.circle.fill").font(.system(size: 80))
                    }
                    Text("Touche le micro pour commencer. Tu peux faire des pauses.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(24)
            .frame(maxHeight: .infinity)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { recorder.stopDiscarding(); dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(recorder.recordingKey != nil)
        .onDisappear { if recorder.recordingKey == "sheet" { recorder.stopDiscarding() } }
    }
}

struct SplitSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: StoryProject
    let episode: StoryProject.Episode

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
        NavigationStack {
            Form {
                if analyzing {
                    HStack { ProgressView(); Text("Analyse du fichier (chapitres, silences)…") }
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let d = probe?.duration {
                    Section {
                        Picker("Découper", selection: $mode) {
                            if (probe?.chapters.count ?? 0) > 1 { Text("Aux chapitres du fichier").tag(Mode.chapters) }
                            Text("Aux silences").tag(Mode.silences)
                            Text("Toutes les \(minutes) min").tag(Mode.every)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        if mode == .every {
                            Stepper("Toutes les \(minutes) min", value: $minutes, in: 2...60)
                        }
                    } footer: {
                        Text("Durée : \(d.storyDuration) · \(probe?.chapters.count ?? 0) chapitre(s) · \(silences.count) silence(s). Les coupes se font au silence le plus proche.")
                    }
                    Section("\(parts.count) épisodes") {
                        ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                            HStack {
                                Text(p.title ?? "\(episode.title) – \(i + 1)").lineLimit(1)
                                Spacer()
                                Text(clock(p.start) + " → " + clock(p.end)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Découper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Découper") {
                        model.split(episode, of: project.id, into: parts)
                        dismiss()
                    }
                    .disabled(parts.count < 2)
                }
            }
        }
        .task {
            guard let audio = episode.audio else { return }
            let url = model.mediaURL(audio, in: project)
            do {
                let p = try await AudioSplitter.probeAV(url)
                silences = try await Task.detached { try AudioSplitter.silencesAV(url) }.value
                probe = p
                if p.chapters.count > 1 { mode = .chapters }
            } catch {
                failure = "Fichier illisible : \(error.localizedDescription)"
            }
            analyzing = false
        }
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Duration of an audio file, read once.
enum AudioInfo {
    @MainActor private static var cache: [URL: String] = [:]
    @MainActor static func describe(_ url: URL) -> String {
        if let c = cache[url] { return c }
        var text = url.pathExtension.uppercased()
        if let player = try? AVAudioPlayer(contentsOf: url), player.duration > 0 {
            text = player.duration < 60 ? "\(Int(player.duration)) s" : player.duration.storyDuration
        }
        cache[url] = text
        return text
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
