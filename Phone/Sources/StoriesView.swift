import LuniiKit
import SwiftUI
import UniformTypeIdentifiers

/// The stories on the device, in the device's order.
struct StoriesView: View {
    @Environment(PhoneModel.self) private var model
    @State private var importMode: ImportMode?
    @State private var pendingDelete: DeviceStory?
    @State private var showNightMode = false

    enum ImportMode { case install, preview }

    static let packTypes: [UTType] = [.zip, UTType(filenameExtension: "7z") ?? .archive, .archive, .folder, .data]

    var body: some View {
        let dev = model.device
        List {
            if let dev {
                Section {
                    DeviceHeader(device: dev, free: model.space.free, total: model.space.total, count: model.stories.count)
                }
            }
            Section {
                if model.stories.isEmpty {
                    ContentUnavailableView("Aucune histoire", systemImage: "book.closed",
                                           description: Text("Touche + pour installer un pack depuis l'app Fichiers."))
                }
                ForEach(model.stories) { story in
                    NavigationLink(value: story) { StoryRow(story: story) }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { pendingDelete = story } label: { Label("Supprimer", systemImage: "trash") }
                            Button { model.setHidden(story.uuid, !story.hidden) } label: {
                                Label(story.hidden ? "Afficher" : "Cacher", systemImage: story.hidden ? "eye" : "eye.slash")
                            }
                            .tint(.gray)
                        }
                        .swipeActions(edge: .leading) {
                            if dev?.supportsNightMode == true {
                                Button { model.setNightMode(story.uuid, !story.nightMode) } label: {
                                    Label(story.nightMode ? "Mode jour" : "Mode nuit", systemImage: story.nightMode ? "sun.max" : "moon")
                                }
                                .tint(.indigo)
                            }
                            Button { model.simulate(story) } label: { Label("Écouter", systemImage: "play") }
                                .tint(.accentColor)
                        }
                        .contextMenu {
                            Button { model.simulate(story) } label: { Label("Écouter", systemImage: "play") }
                            if dev?.supportsNightMode == true {
                                Button { model.setNightMode(story.uuid, !story.nightMode) } label: {
                                    Label(story.nightMode ? "Retirer du mode nuit" : "Mettre en mode nuit", systemImage: "moon")
                                }
                            }
                            Button { model.setHidden(story.uuid, !story.hidden) } label: {
                                Label(story.hidden ? "Afficher sur la Lunii" : "Cacher sur la Lunii", systemImage: "eye.slash")
                            }
                            Button(role: .destructive) { pendingDelete = story } label: { Label("Supprimer", systemImage: "trash") }
                        }
                }
                .onMove { model.reorder(from: $0, to: $1) }
            } header: {
                Text("Histoires")
            } footer: {
                if !model.stories.isEmpty {
                    Text("Touche « Modifier » pour changer l'ordre. Glisse une histoire vers la gauche pour la supprimer ou la cacher, vers la droite pour l'écouter.")
                }
            }
        }
        .navigationTitle(dev?.modelName ?? "Lunii")
        .navigationDestination(for: DeviceStory.self) { StoryDetailView(id: $0.uuid) }
        .refreshable {
            model.reconnect()
            model.reloadStories()
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton() }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button { importMode = .install } label: { Label("Installer des packs…", systemImage: "square.and.arrow.down") }
                    Button { importMode = .preview } label: { Label("Écouter un pack…", systemImage: "headphones") }
                } label: {
                    Image(systemName: "plus")
                }
                NavigationLink { DeviceToolsView() } label: { Image(systemName: "wrench.and.screwdriver") }
                    .accessibilityLabel("Outils")
                Menu {
                    if dev?.supportsNightMode == true, dev?.config != nil {
                        Button { showNightMode = true } label: { Label("Réglages du mode nuit", systemImage: "moon.stars") }
                    }
                    Button {
                        Task { await model.refreshCatalog() }
                    } label: {
                        Label(model.catalogRefreshing ? "Mise à jour du catalogue…" : "Mettre à jour le catalogue", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.catalogRefreshing)
                    Toggle(isOn: Binding(get: { model.normalizeVolume }, set: { model.normalizeVolume = $0 })) {
                        Label("Harmoniser le volume à l'installation", systemImage: "speaker.wave.2")
                    }
                    Divider()
                    Button(role: .destructive) { model.forget() } label: { Label("Changer de Lunii", systemImage: "arrow.left.arrow.right") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .fileImporter(isPresented: Binding(get: { importMode != nil }, set: { if !$0 { importMode = nil } }),
                      allowedContentTypes: Self.packTypes, allowsMultipleSelection: importMode == .install) { [importMode] result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                if importMode == .preview { model.simulate(pack: urls[0]) } else { model.install(urls) }
            case .failure(let error):
                model.alert = error.localizedDescription
            }
        }
        .confirmationDialog(pendingDelete.map { "Supprimer « \(model.title(of: $0.uuid)) » ?" } ?? "",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Supprimer de la Lunii", role: .destructive) {
                if let s = pendingDelete { model.remove([s.uuid]) }
                pendingDelete = nil
            }
        } message: {
            if let s = pendingDelete, model.catalog.isOfficial(s.uuid) {
                Text("C'est une histoire officielle : pour la remettre, il faudra la retélécharger avec l'app Luniistore.")
            } else {
                Text("Pour la remettre, il faudra réinstaller son pack.")
            }
        }
        .sheet(isPresented: $showNightMode) {
            if let config = dev?.config { NightModeView(config: config) }
        }
    }
}

struct DeviceHeader: View {
    let device: Storyteller
    let free: Int64
    let total: Int64
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: device.isFlam ? "flame" : "moon.stars.fill").foregroundStyle(.tint)
                Text(device.volumeName).font(.headline)
                Spacer()
                Text(count == 1 ? "1 histoire" : "\(count) histoires").foregroundStyle(.secondary)
            }
            if total > 0 {
                ProgressView(value: Double(total - free), total: Double(total))
                Text("\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) libres sur \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let blocker = device.installBlocker {
                Label(blocker, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
    }
}

struct StoryThumbnail: View {
    let image: UIImage?
    var width: CGFloat = 64

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "book.closed").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: width, height: width * 3 / 4)
        .clipShape(RoundedRectangle(cornerRadius: width / 10))
    }
}

struct StoryRow: View {
    @Environment(PhoneModel.self) private var model
    let story: DeviceStory

    var body: some View {
        HStack(spacing: 12) {
            StoryThumbnail(image: model.thumbnails[story.uuid])
                .opacity(story.hidden ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title(of: story.uuid)).lineLimit(2)
                HStack(spacing: 6) {
                    if story.nightMode { Label("Nuit", systemImage: "moon.fill").foregroundStyle(.indigo) }
                    if story.hidden { Label("Cachée", systemImage: "eye.slash") }
                    if !model.catalog.isOfficial(story.uuid) { Text("Perso") }
                }
                .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            }
        }
    }
}

struct StoryDetailView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var size: Int64?
    @State private var confirmDelete = false

    var body: some View {
        if let story = model.stories.first(where: { $0.uuid == id }) {
            let info = model.catalog.info(for: id)
            List {
                Section {
                    VStack(spacing: 12) {
                        StoryThumbnail(image: model.thumbnails[id], width: 240)
                        Text(model.title(of: id)).font(.title3.bold()).multilineTextAlignment(.center)
                        if let subtitle = info?.subtitle, !subtitle.isEmpty { Text(subtitle).foregroundStyle(.secondary) }
                        Button { model.simulate(story) } label: {
                            Label("Écouter", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                if let text = info?.description, !text.isEmpty {
                    Section("Résumé") { Text(text) }
                }
                Section {
                    if model.device?.supportsNightMode == true {
                        Toggle("Mode nuit", isOn: Binding(get: { story.nightMode }, set: { model.setNightMode(id, $0) }))
                    }
                    Toggle("Cachée sur la Lunii", isOn: Binding(get: { story.hidden }, set: { model.setHidden(id, $0) }))
                } footer: {
                    Text("Une histoire cachée reste sur la carte, mais la Lunii ne la montre plus et la synchronisation Luniistore n'y touche pas.")
                }
                Section {
                    LabeledContent("Source", value: info?.official == true ? "Catalogue officiel" : "Histoire perso")
                    if let age = info?.ageMin { LabeledContent("Âge", value: "\(age) ans et +") }
                    if let d = info?.duration, d > 0 {
                        LabeledContent("Durée", value: Duration.seconds(d).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                    }
                    if let size { LabeledContent("Taille", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
                    LabeledContent("Dossier", value: id.shortID).font(.body.monospaced())
                }
                Section {
                    Button("Supprimer de la Lunii", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle(model.title(of: id))
            .navigationBarTitleDisplayMode(.inline)
            .task { size = await model.size(of: story) }
            .confirmationDialog("Supprimer « \(model.title(of: id)) » ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    model.remove([id])
                    dismiss()
                }
            } message: {
                Text(model.catalog.isOfficial(id)
                     ? "C'est une histoire officielle : pour la remettre, il faudra la retélécharger avec l'app Luniistore."
                     : "Pour la remettre, il faudra réinstaller son pack.")
            }
        } else {
            ContentUnavailableView("Histoire introuvable", systemImage: "book.closed")
        }
    }
}

struct NightModeView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var config: LuniiConfig

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Activer le mode nuit", isOn: $config.nightModeEnabled)
                } footer: {
                    Text("Le soir, la Lunii enchaîne quelques histoires marquées « mode nuit » puis s'éteint.")
                }
                Section {
                    Toggle("Limiter le volume", isOn: $config.limitVolume)
                    Toggle("Enchaîner les histoires", isOn: $config.autoplay)
                    Stepper("Histoires à la suite : \(config.storyCount)", value: $config.storyCount, in: 1...8)
                        .disabled(!config.autoplay)
                    Toggle("Revenir au mode jour après extinction", isOn: $config.backToDayMode)
                }
                .disabled(!config.nightModeEnabled)
            }
            .navigationTitle("Mode nuit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") { model.saveConfig(config); dismiss() }
                }
            }
        }
    }
}
