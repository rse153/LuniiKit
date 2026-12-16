import LuniiKit
import SwiftUI
import UniformTypeIdentifiers

/// The packs kept in a folder (iCloud Drive…), to install on the Lunii whenever wanted.
struct LibraryTab: View {
    @Environment(PhoneModel.self) private var model
    @State private var choosingFolder = false
    @State private var adding = false
    @State private var selection = Set<String>()
    @State private var editMode: EditMode = .inactive
    @State private var pendingDelete: [LibraryPack] = []

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Group {
                if model.hasLibrary {
                    list
                } else {
                    welcome
                }
            }
            .navigationTitle("Bibliothèque")
            .navigationDestination(for: LibraryPack.self) { LibraryDetail(item: $0) }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.chooseLibrary(url) }
        }
    }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "books.vertical.fill").font(.system(size: 56)).foregroundStyle(.tint).padding(.top, 40)
                Text("Ta bibliothèque de packs").font(.title2.bold())
                Text("Choisis le dossier où tu ranges tes packs, par exemple un dossier « Lunii » dans iCloud Drive. S'il est partagé, toute la famille voit les mêmes histoires, sur iPhone comme sur Mac.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button { choosingFolder = true } label: {
                    Label("Choisir le dossier", systemImage: "folder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Text("Les packs restés dans iCloud apparaissent quand même : ils sont téléchargés seulement au moment de les installer ou de les écouter.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(24)
        }
    }

    private var list: some View {
        @Bindable var model = model
        let entries = model.libraryEntries
        return List(selection: $selection) {
            Section {
                FilterBar()
            }
            Section {
                if entries.isEmpty {
                    if model.libraryItems.isEmpty {
                        ContentUnavailableView(model.libraryScanning ? "Lecture du dossier…" : "Bibliothèque vide", systemImage: "books.vertical",
                                               description: Text("Touche + pour ajouter des packs depuis l'app Fichiers."))
                    } else {
                        ContentUnavailableView {
                            Label("Aucun pack ne correspond", systemImage: "line.3.horizontal.decrease.circle")
                        } actions: {
                            Button("Effacer les filtres") { model.libraryFilter.reset(); model.librarySearch = "" }
                        }
                    }
                }
                ForEach(entries) { entry in
                    NavigationLink(value: entry.item) { LibraryRow(entry: entry) }
                        .tag(entry.id)
                        .swipeActions(edge: .leading) {
                            Button { model.installFromLibrary([entry.item]) } label: { Label("Installer", systemImage: "square.and.arrow.down") }
                                .tint(.accentColor)
                            Button { model.listen(entry.item) } label: { Label("Écouter", systemImage: "play") }
                                .tint(.green)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { pendingDelete = [entry.item] } label: { Label("Supprimer", systemImage: "trash") }
                            if let id = entry.uuid {
                                Button { model.toggleFavorite(id) } label: {
                                    Label(entry.favorite ? "Retirer des favoris" : "Favori", systemImage: entry.favorite ? "star.slash" : "star")
                                }
                                .tint(.yellow)
                            }
                        }
                }
            } header: {
                Text("\(entries.count) sur \(model.libraryItems.count) packs · \(model.libraryName)")
            } footer: {
                if !entries.isEmpty {
                    Text("Glisse un pack vers la droite pour l'installer ou l'écouter, vers la gauche pour le mettre en favori ou le supprimer. ☁︎ : pas encore téléchargé sur cet iPhone.")
                }
            }
        }
        .environment(\.editMode, $editMode)
        .searchable(text: $model.librarySearch, prompt: "Titre, auteur, thème…")
        .refreshable { model.rescanLibrary() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(editMode.isEditing ? "OK" : "Choisir") {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    if !editMode.isEditing { selection = [] }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if model.libraryScanning { ProgressView() }
                Menu {
                    Button { adding = true } label: { Label("Ajouter des packs…", systemImage: "plus") }
                    Button { model.rescanLibrary() } label: { Label("Relire le dossier", systemImage: "arrow.clockwise") }
                    Toggle(isOn: Binding(get: { model.copyToLibrary }, set: { model.copyToLibrary = $0 })) {
                        Label("Ranger ici les packs installés depuis Fichiers", systemImage: "tray.and.arrow.down")
                    }
                    Divider()
                    Button { choosingFolder = true } label: { Label("Changer de dossier…", systemImage: "folder") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
            if editMode.isEditing {
                ToolbarItemGroup(placement: .bottomBar) {
                    let chosen = model.libraryItems.filter { selection.contains($0.id) }
                    Button(role: .destructive) { pendingDelete = chosen } label: { Image(systemName: "trash") }
                        .disabled(chosen.isEmpty)
                    Spacer()
                    Button {
                        model.installFromLibrary(chosen)
                        selection = []
                        editMode = .inactive
                    } label: {
                        Text(chosen.isEmpty ? "Installer" : "Installer (\(chosen.count))").bold()
                    }
                    .disabled(chosen.isEmpty)
                }
            }
        }
        .fileImporter(isPresented: $adding, allowedContentTypes: StoriesView.packTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty { model.addToLibrary(urls) }
        }
        .confirmationDialog(pendingDelete.count == 1 ? "Supprimer « \(model.libraryTitle(pendingDelete[0])) » de la bibliothèque ?" : "Supprimer \(pendingDelete.count) packs de la bibliothèque ?",
                            isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }),
                            titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                model.deleteFromLibrary(pendingDelete)
                pendingDelete = []
                selection = []
            }
        } message: {
            Text("Le fichier est effacé du dossier, pour tous ceux qui le partagent. Les histoires déjà installées sur la Lunii restent.")
        }
    }
}

/// Filters and sort order, as a row of menus.
private struct FilterBar: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let f = model.libraryFilter
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(model.libraryAges, id: \.self) { age in
                        Toggle("\(age)+ ans", isOn: Binding(get: { f.ages.contains(age) },
                                                            set: { on in if on { model.libraryFilter.ages.insert(age) } else { model.libraryFilter.ages.remove(age) } }))
                    }
                } label: { Pill(text: f.ages.isEmpty ? "Âge" : f.ages.sorted().map { "\($0)+" }.joined(separator: ", "), icon: "figure.child", on: !f.ages.isEmpty) }
                Menu {
                    ForEach(LibraryFilter.Duration.allCases) { d in
                        Toggle(d.rawValue, isOn: Binding(get: { f.durations.contains(d) },
                                                         set: { on in if on { model.libraryFilter.durations.insert(d) } else { model.libraryFilter.durations.remove(d) } }))
                    }
                } label: { Pill(text: "Durée", icon: "clock", on: !f.durations.isEmpty) }
                Menu {
                    Picker("Origine", selection: $model.libraryFilter.origin) {
                        Text("Toutes").tag(LibraryFilter.Origin?.none)
                        ForEach(LibraryFilter.Origin.allCases) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    Picker("Lunii", selection: $model.libraryFilter.presence) {
                        Text("Sur la Lunii ou non").tag(LibraryFilter.Presence?.none)
                        ForEach(LibraryFilter.Presence.allCases) { Text($0.rawValue).tag(Optional($0)) }
                    }
                } label: { Pill(text: f.origin?.rawValue ?? f.presence?.rawValue ?? "Origine", icon: "circle.hexagongrid", on: f.origin != nil || f.presence != nil) }
                Button { model.libraryFilter.favoritesOnly.toggle() } label: { Pill(text: "Favoris", icon: "star", on: f.favoritesOnly) }
                Button { model.libraryFilter.nightModeOnly.toggle() } label: { Pill(text: "Mode nuit", icon: "moon", on: f.nightModeOnly) }
                let dups = model.libraryDuplicateCount
                if dups > 0 {
                    Button { model.libraryFilter.duplicatesOnly.toggle() } label: { Pill(text: "Doublons (\(dups))", icon: "plus.square.on.square", on: f.duplicatesOnly) }
                }
                Menu {
                    Picker("Trier par", selection: $model.libraryFilter.sort) {
                        ForEach(LibraryFilter.Sort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Ordre croissant", isOn: $model.libraryFilter.ascending)
                } label: { Pill(text: f.sort.rawValue, icon: f.ascending ? "arrow.up" : "arrow.down", on: false) }
                if f.isActive {
                    Button("Effacer") { model.libraryFilter.reset() }.font(.subheadline)
                }
            }
            .buttonStyle(.plain)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
    }
}

struct Pill: View {
    let text: String
    let icon: String
    let on: Bool
    var body: some View {
        Label(text, systemImage: icon)
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
            .foregroundStyle(on ? Color.white : Color.primary)
    }
}

struct LibraryRow: View {
    @Environment(PhoneModel.self) private var model
    let entry: LibraryEntry

    var body: some View {
        HStack(spacing: 12) {
            Cover(image: model.libraryImages[entry.id])
                .onAppear { model.loadLibraryImage(entry.item) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if entry.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
                    Text(entry.title).lineLimit(2)
                }
                HStack(spacing: 6) {
                    if let a = entry.age { Text("\(a)+") }
                    if let d = entry.duration { Text(d.storyDuration) }
                    Text(ByteCountFormatter.string(fromByteCount: entry.item.size, countStyle: .file))
                    if entry.item.inCloud == true { Image(systemName: "icloud.and.arrow.down") }
                    if entry.nightMode { Image(systemName: "moon.fill") }
                    if entry.duplicate != nil { Image(systemName: "plus.square.on.square").foregroundStyle(.orange) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if entry.onDevice {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Sur la Lunii")
            }
        }
    }
}

/// A 4:3 picture (the Lunii's screen ratio).
struct Cover: View {
    let image: UIImage?
    var width: CGFloat = 64

    var body: some View {
        Color.secondary.opacity(0.15)
            .frame(width: width, height: width * 3 / 4)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "book.closed").foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct LibraryDetail: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: LibraryPack
    @State private var confirmDelete = false

    var body: some View {
        let entry = model.libraryEntries.first { $0.id == item.id }
            ?? LibraryEntry(item: item, title: model.libraryTitle(item), info: nil, age: nil, onDevice: false, favorite: false)
        let info = entry.info
        List {
            Section {
                VStack(spacing: 12) {
                    Cover(image: model.libraryImages[item.id], width: 260)
                    Text(entry.title).font(.title3.bold()).multilineTextAlignment(.center)
                    if let s = info?.subtitle, !s.isEmpty { Text(s).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                Button { model.installFromLibrary([item]) } label: {
                    Label(entry.onDevice ? "Réinstaller sur la Lunii" : "Installer sur la Lunii", systemImage: "square.and.arrow.down")
                }
                Button { model.listen(item) } label: { Label("Écouter", systemImage: "play") }
                if let id = entry.uuid {
                    Button { model.toggleFavorite(id) } label: {
                        Label(entry.favorite ? "Retirer des favoris" : "Ajouter aux favoris", systemImage: entry.favorite ? "star.slash" : "star")
                    }
                }
            }
            Section("Informations") {
                if let a = entry.age { LabeledContent("Âge", value: "\(a) ans et plus") }
                if let d = entry.duration { LabeledContent("Durée", value: d.storyDuration) }
                LabeledContent("Origine", value: entry.official ? "Officielle Lunii" : "Communauté")
                if entry.nightMode { LabeledContent("Mode nuit", value: "Oui") }
                LabeledContent("Sur la Lunii", value: entry.onDevice ? "Oui" : "Non")
                LabeledContent("Taille", value: ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                LabeledContent("Fichier", value: item.path)
                if item.inCloud == true { LabeledContent("iCloud", value: "Pas encore téléchargé") }
                if let a = info?.authors, !a.isEmpty { LabeledContent("Auteurs", value: a.joined(separator: ", ")) }
                if let t = info?.tellers, !t.isEmpty { LabeledContent("Conteurs", value: t.joined(separator: ", ")) }
                if let dup = entry.duplicate { Text(dup).font(.footnote).foregroundStyle(.orange) }
                if let e = item.error { Text(e).font(.footnote).foregroundStyle(.red) }
            }
            if let d = info?.description, !d.isEmpty {
                Section("Résumé") { Text(StoryCatalog.stripHTML(d)) }
            }
            Section {
                Button("Supprimer de la bibliothèque", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.loadLibraryImage(item) }
        .confirmationDialog("Supprimer « \(entry.title) » de la bibliothèque ?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                model.deleteFromLibrary([item])
                dismiss()
            }
        } message: {
            Text("Le fichier est effacé du dossier, pour tous ceux qui le partagent.")
        }
    }
}
