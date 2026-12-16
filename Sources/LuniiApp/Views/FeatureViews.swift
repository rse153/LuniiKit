import Charts
import LuniiKit
import SwiftUI

private func bytes(_ n: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowsNonnumericFormatting = false
    return f.string(fromByteCount: n)
}

// MARK: Library

struct LibraryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let entries = model.libraryEntries
        VStack(spacing: 0) {
            HStack {
                Text(model.library.folder.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { NSWorkspace.shared.open(model.library.folder) } label: { Image(systemName: "folder") }.help("Ouvrir dans le Finder")
                Button { model.rescanLibrary() } label: { Image(systemName: "arrow.clockwise") }.help("Relire le dossier")
            }
            .padding(.horizontal, 10).padding(.top, 10)
            LibraryFilterBar(filter: $model.libraryFilter, ages: model.libraryAges, hasDevice: model.device != nil,
                             duplicates: model.libraryDuplicateCount)
                .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            if model.libraryItems.isEmpty {
                ContentUnavailableView {
                    Label("Bibliothèque vide", systemImage: "books.vertical")
                } description: {
                    Text("Glisse des packs ici pour les ranger sur ton Mac. Tu pourras les remettre sur la Lunii quand tu veux.")
                }
                .frame(maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView {
                    Label("Aucun pack ne correspond", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Effacer les filtres") { model.libraryFilter.reset(); model.filter = "" }
                }
                .frame(maxHeight: .infinity)
            } else {
                List(entries, selection: $model.librarySelection) { entry in
                    LibraryRow(entry: entry).tag(entry.id)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if ids.count == 1, let item = model.libraryItems.first(where: { ids.contains($0.id) }) {
                        Button("Écouter") { model.listen(item) }
                        if let id = item.identity?.uuid {
                            Button(model.favorites.contains(id) ? "Retirer des favoris" : "Ajouter aux favoris") { model.toggleFavorite(id) }
                        }
                    }
                    Button("Installer sur l'appareil") { install(ids) }.disabled(model.device == nil)
                    if ids.count == 1, let item = model.libraryItems.first(where: { ids.contains($0.id) }) {
                        Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.library.url(of: item)]) }
                    }
                    Divider()
                    Button(ids.count > 1 ? "Mettre \(ids.count) packs à la corbeille" : "Mettre à la corbeille", role: .destructive) { model.trashLibraryItems(ids) }
                } primaryAction: { ids in
                    // Double-click: listen (installing stays an explicit action).
                    if ids.count == 1, let item = model.libraryItems.first(where: { ids.contains($0.id) }) { model.listen(item) }
                }
            }
            HStack {
                let shown = entries.count == model.libraryItems.count ? "\(entries.count) packs" : "\(entries.count) sur \(model.libraryItems.count) packs"
                Text("\(shown) · \(bytes(entries.reduce(0) { $0 + $1.item.size }))").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Ajouter des packs…") {
                    let p = NSOpenPanel()
                    p.allowsMultipleSelection = true
                    p.canChooseDirectories = true
                    if p.runModal() == .OK { model.addToLibrary(p.urls) }
                }
                Button("Installer la sélection") { install(model.librarySelection) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.librarySelection.isEmpty || model.device == nil || model.isBusy)
            }
            .padding(10)
            .background(.bar)
        }
    }

    private func install(_ ids: Set<String>) {
        let urls = model.libraryItems.filter { ids.contains($0.id) }.map { model.library.url(of: $0) }
        model.install(urls)
    }
}

/// Filter chips (age, duration, origin, presence, night mode, favourites) and the sort menu.
struct LibraryFilterBar: View {
    @Binding var filter: LibraryFilter
    let ages: [Int]
    let hasDevice: Bool
    var duplicates = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Âge").font(.callout).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ages, id: \.self) { a in
                            Chip(title: "\(a)+", on: filter.ages.contains(a)) { toggle(&filter.ages, a) }
                        }
                    }
                }
                Spacer(minLength: 8)
                sortMenu
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Menu {
                        ForEach(LibraryFilter.Duration.allCases) { d in
                            Toggle(d.rawValue, isOn: Binding(get: { filter.durations.contains(d) }, set: { _ in toggle(&filter.durations, d) }))
                        }
                    } label: { ChipLabel(title: filter.durations.isEmpty ? "Durée" : filter.durations.map(\.rawValue).sorted().joined(separator: ", "),
                                         symbol: "clock", on: !filter.durations.isEmpty) }
                        .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    Menu {
                        Picker("Origine", selection: $filter.origin) {
                            Text("Toutes").tag(LibraryFilter.Origin?.none)
                            ForEach(LibraryFilter.Origin.allCases) { Text($0.rawValue).tag(Optional($0)) }
                        }.pickerStyle(.inline)
                    } label: { ChipLabel(title: filter.origin?.rawValue ?? "Origine", symbol: "seal", on: filter.origin != nil) }
                        .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    if hasDevice {
                        Menu {
                            Picker("Lunii", selection: $filter.presence) {
                                Text("Toutes").tag(LibraryFilter.Presence?.none)
                                ForEach(LibraryFilter.Presence.allCases) { Text($0.rawValue).tag(Optional($0)) }
                            }.pickerStyle(.inline)
                        } label: { ChipLabel(title: filter.presence?.rawValue ?? "Sur la Lunii", symbol: "externaldrive", on: filter.presence != nil) }
                            .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    }
                    Chip(title: "Mode nuit", symbol: "moon.zzz", on: filter.nightModeOnly) { filter.nightModeOnly.toggle() }
                    Chip(title: "Favoris", symbol: "star", on: filter.favoritesOnly) { filter.favoritesOnly.toggle() }
                    if duplicates > 0 || filter.duplicatesOnly {
                        Chip(title: "Doublons (\(duplicates))", symbol: "square.on.square", on: filter.duplicatesOnly) { filter.duplicatesOnly.toggle() }
                    }
                    if filter.isActive {
                        Button("Effacer les filtres") { filter.reset() }.buttonStyle(.link).font(.callout)
                    }
                }
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Trier par", selection: $filter.sort) {
                ForEach(LibraryFilter.Sort.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.inline)
            Divider()
            Picker("Ordre", selection: $filter.ascending) {
                Text("Croissant").tag(true)
                Text("Décroissant").tag(false)
            }.pickerStyle(.inline)
        } label: {
            Label(filter.sort.rawValue, systemImage: filter.ascending ? "arrow.up" : "arrow.down")
        }
        .fixedSize()
        .help("Trier")
    }

    private func toggle<T: Hashable>(_ set: inout Set<T>, _ v: T) {
        if set.contains(v) { set.remove(v) } else { set.insert(v) }
    }
}

struct Chip: View {
    let title: String
    var symbol: String?
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { ChipLabel(title: title, symbol: symbol, on: on) }.buttonStyle(.plain)
    }
}

struct ChipLabel: View {
    let title: String
    var symbol: String?
    let on: Bool
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: on ? symbol + ".fill" : symbol).imageScale(.small) }
            Text(title).lineLimit(1)
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(on ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.15), in: Capsule())
        .foregroundStyle(on ? Color.white : Color.primary)
        .contentShape(Capsule())
    }
}

struct LibraryRow: View {
    @Environment(AppModel.self) private var model
    let entry: LibraryEntry

    var body: some View {
        let item = entry.item
        HStack(spacing: 12) {
            Thumbnail(image: entry.uuid.flatMap { model.thumbnails[$0] })
                .frame(width: 48, height: 36)
                .onAppear { model.loadLibraryThumbnail(item) }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).lineLimit(1)
                if let e = item.error {
                    Text(e).font(.caption).foregroundStyle(.orange).lineLimit(1)
                } else {
                    Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let d = entry.duplicate { Image(systemName: "square.on.square").foregroundStyle(.orange).help(d) }
            if entry.nightMode { Image(systemName: "moon.zzz.fill").foregroundStyle(.indigo).help("Compatible mode nuit") }
            if entry.onDevice { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Déjà sur la Lunii") }
            if let id = entry.uuid {
                Button { model.toggleFavorite(id) } label: {
                    Image(systemName: entry.favorite ? "star.fill" : "star").foregroundStyle(entry.favorite ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(entry.favorite ? "Retirer des favoris" : "Ajouter aux favoris")
            }
            Button { model.listen(item) } label: { Image(systemName: "play.circle.fill").font(.title2) }
                .buttonStyle(.borderless)
                .help("Écouter l'histoire comme sur la Lunii")
                .disabled(item.identity == nil || model.previewLoading != nil)
            if item.inCloud == true {
                Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary).help("Pas encore téléchargé depuis iCloud : il le sera à l'installation.")
            }
            Text(bytes(item.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
        }
    }

    private var details: String {
        var parts: [String] = []
        if let a = entry.age { parts.append("\(a)+") }
        if let d = entry.duration { parts.append(d.storyDuration) }
        parts.append(entry.official ? "Officielle" : "Communauté")
        if let t = entry.info?.tellers.first { parts.append("raconté par \(t)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: Collections

struct CollectionsView: View {
    @Environment(AppModel.self) private var model
    let device: Storyteller
    @State private var editing: StoryCollection?

    var body: some View {
        let active = device.activeCollection(in: model.collections)?.id
        VStack(alignment: .leading, spacing: 0) {
            Text("Une collection montre seulement certaines histoires sur l'appareil (les autres sont cachées, pas effacées). Pratique pour « Le soir », « Les vacances » ou un enfant.")
                .font(.callout).foregroundStyle(.secondary).padding(12)
            if model.collections.isEmpty {
                ContentUnavailableView("Aucune collection", systemImage: "rectangle.stack",
                                       description: Text("Crée-en une à partir des histoires visibles en ce moment."))
                    .frame(maxHeight: .infinity)
            } else {
                List(model.collections) { c in
                    HStack {
                        Image(systemName: c.symbol).frame(width: 24).foregroundStyle(.tint)
                        VStack(alignment: .leading) {
                            Text(c.name).font(.headline)
                            Text("\(c.stories.count) histoire(s)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if c.id == active {
                            Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Appliquer") { model.apply(c) }.disabled(model.isBusy)
                        }
                        Button { editing = c } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                        Button(role: .destructive) { model.deleteCollection(c) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
            }
            HStack {
                Spacer()
                Button("Tout afficher") { model.apply(StoryCollection(name: "Tout", stories: device.stories.map(\.uuid))) }
                Button("Nouvelle collection…") { editing = device.currentCollection(named: "Nouvelle collection") }
                    .buttonStyle(.borderedProminent)
            }
            .padding(10)
            .background(.bar)
        }
        .sheet(item: $editing) { c in CollectionEditor(collection: c) }
    }
}

struct CollectionEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var collection: StoryCollection
    private let symbols = ["star", "moon.stars", "sun.max", "airplane", "car", "heart", "figure.child", "music.note", "graduationcap", "tree"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Nom", text: $collection.name).font(.title3)
            HStack {
                ForEach(symbols, id: \.self) { s in
                    Button { collection.symbol = s } label: { Image(systemName: s).frame(width: 24, height: 24) }
                        .buttonStyle(.borderless)
                        .background(collection.symbol == s ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            List {
                ForEach(model.stories) { s in
                    Toggle(isOn: Binding(get: { collection.stories.contains(s.uuid) },
                                         set: { on in if on { collection.stories.append(s.uuid) } else { collection.stories.removeAll { $0 == s.uuid } } })) {
                        Text(model.title(of: s.uuid))
                    }
                }
            }
            .frame(minHeight: 280)
            HStack {
                Text("\(collection.stories.count) histoire(s) choisie(s)").foregroundStyle(.secondary)
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Enregistrer") { model.saveCollection(collection); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(collection.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: Storage

struct StorageView: View {
    @Environment(AppModel.self) private var model
    let device: Storyteller
    @State private var report: CardReport?

    var body: some View {
        ScrollView {
            if let r = report {
                VStack(alignment: .leading, spacing: 20) {
                    let slices: [(String, Int64, Color)] = [("Histoires visibles", r.storiesSize - r.hiddenSize, .accentColor),
                                                             ("Histoires cachées", r.hiddenSize, .purple),
                                                             ("Système", r.otherSize, .gray),
                                                             ("Libre", r.free, .green.opacity(0.5))]
                    HStack(alignment: .center, spacing: 24) {
                        Chart(slices, id: \.0) { s in
                            SectorMark(angle: .value("Taille", s.1), innerRadius: .ratio(0.6), angularInset: 1)
                                .foregroundStyle(s.2)
                        }
                        .frame(width: 180, height: 180)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(slices, id: \.0) { s in
                                HStack { Circle().fill(s.2).frame(width: 10); Text(s.0); Spacer(); Text(bytes(s.1)).monospacedDigit() }
                            }
                            Divider()
                            HStack { Text("Total").bold(); Spacer(); Text(bytes(r.total)).monospacedDigit() }
                        }
                        .frame(maxWidth: 320)
                    }
                    GroupBox("Les plus grosses histoires") {
                        Chart(r.entries.prefix(10)) { e in
                            BarMark(x: .value("Taille", Double(e.size) / 1_000_000), y: .value("Histoire", e.title))
                                .foregroundStyle(e.story.hidden ? Color.purple : .accentColor)
                        }
                        .chartXAxisLabel("Mo")
                        .frame(height: CGFloat(min(10, r.entries.count)) * 28 + 30)
                    }
                    if !r.duplicates.isEmpty {
                        GroupBox("Doublons possibles (même titre)") {
                            ForEach(r.duplicates, id: \.first!.id) { g in
                                HStack { Text(g[0].title); Spacer(); Text("×\(g.count) · \(bytes(g.reduce(0) { $0 + $1.size }))").foregroundStyle(.secondary) }
                            }
                        }
                    }
                    GroupBox {
                        if r.unprotected.isEmpty {
                            Label("Chaque histoire est dans la bibliothèque ou dans la dernière sauvegarde.", systemImage: "checkmark.shield.fill")
                                .foregroundStyle(.green)
                        } else {
                            VStack(alignment: .leading) {
                                ForEach(r.unprotected) { Text("• \($0.title)") }
                                Button("Sauvegarder la carte maintenant") { model.backup() }.disabled(model.isBusy)
                            }
                        }
                    } label: { Text("Ni dans la bibliothèque, ni sauvegardées") }
                    Text("La Lunii ne garde pas l'historique d'écoute : impossible de savoir quelles histoires ne sont jamais écoutées.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            } else {
                ProgressView("Analyse de la carte…").padding(40)
            }
        }
        .task(id: model.stories.map(\.uuid)) {
            let dev = device, catalog = model.catalog, lib = model.library
            let backup = CardBackups.list(serial: dev.serial).first
            report = await Task.detached { CardReport(device: dev, catalog: catalog, library: lib, backup: backup) }.value
        }
    }
}

// MARK: Backups

struct BackupsView: View {
    @Environment(AppModel.self) private var model
    let device: Storyteller
    @State private var confirmRestore: CardBackup?

    var body: some View {
        let mine = model.backups.filter { $0.serial == device.serial }
        let others = model.backups.filter { $0.serial != device.serial }
        VStack(spacing: 0) {
            List {
                Section("Sauvegardes de cet appareil") {
                    if mine.isEmpty { Text("Aucune pour l'instant.").foregroundStyle(.secondary) }
                    ForEach(mine) { b in
                        BackupRow(backup: b) {
                            Button("Restaurer…") { confirmRestore = b }.disabled(model.isBusy)
                        }
                    }
                }
                if !others.isEmpty {
                    Section("Autres appareils : transférer leurs histoires ici") {
                        ForEach(others) { b in
                            BackupRow(backup: b) {
                                Button("Transférer ici") { model.transfer(b) }.disabled(model.isBusy)
                            }
                        }
                    }
                }
            }
            HStack {
                Text("Les fichiers identiques sont partagés entre sauvegardes : seules les nouveautés prennent de la place.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Sauvegarder maintenant") { model.backup() }.buttonStyle(.borderedProminent).disabled(model.isBusy)
            }
            .padding(10)
            .background(.bar)
        }
        .confirmationDialog("Remettre la carte dans l'état du \(confirmRestore?.date.formatted(date: .long, time: .shortened) ?? "") ?",
                            isPresented: Binding(get: { confirmRestore != nil }, set: { if !$0 { confirmRestore = nil } })) {
            Button("Restaurer", role: .destructive) { if let b = confirmRestore { model.restore(b) } }
        } message: {
            Text("Les histoires ajoutées depuis seront retirées de la carte.")
        }
    }
}

struct BackupRow<Actions: View>: View {
    @Environment(AppModel.self) private var model
    let backup: CardBackup
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            Image(systemName: "externaldrive.badge.timemachine").foregroundStyle(.tint)
            VStack(alignment: .leading) {
                Text(backup.date.formatted(date: .complete, time: .shortened))
                Text("\(backup.model) n° \(backup.serial) · \(backup.storyCount) histoires · fw \(backup.firmware)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            actions
            Menu {
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup.url]) }
                Button("Supprimer", role: .destructive) { model.deleteBackup(backup) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.vertical, 2)
    }
}

// MARK: Settings

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Prefs.copyToLibrary) private var copyToLibrary = true
    @AppStorage(Prefs.autoBackup) private var autoBackup = true
    @AppStorage(Prefs.backupsToKeep) private var keep = 5
    @AppStorage(Prefs.normalizeVolume) private var normalize = false
    private let ffmpeg = AudioConverter.ffmpegURL()

    var body: some View {
        Form {
            Section("Bibliothèque") {
                LabeledContent("Dossier") {
                    HStack {
                        Text(model.library.folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choisir…") {
                            let p = NSOpenPanel()
                            p.canChooseFiles = false
                            p.canChooseDirectories = true
                            p.canCreateDirectories = true
                            if p.runModal() == .OK, let u = p.url { model.setLibraryFolder(u) }
                        }
                    }
                }
                let studio = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".studio/library")
                if FileManager.default.fileExists(atPath: studio.path), model.library.folder != studio {
                    Button("Utiliser la bibliothèque de STUdio") { model.setLibraryFolder(studio) }
                }
                Toggle("Copier dans la bibliothèque les packs que j'installe", isOn: $copyToLibrary)
            }
            Section("Sauvegardes") {
                Toggle("Sauvegarder la carte à chaque branchement (une fois par jour)", isOn: $autoBackup)
                Stepper("Garder les \(keep) dernières par appareil", value: $keep, in: 1...30)
                Button("Ouvrir le dossier des sauvegardes") { NSWorkspace.shared.open(CardBackups.folder()) }
            }
            Section("Son") {
                Toggle("Harmoniser le volume des histoires installées", isOn: $normalize)
                    .disabled(ffmpeg == nil)
                Text("Évite qu'une histoire soit bien plus forte qu'une autre. Les sons sont réencodés : l'installation est plus longue.")
                    .font(.caption).foregroundStyle(.secondary)
                if ffmpeg == nil {
                    Label("ffmpeg introuvable : les sons qui ne sont pas en MP3 ne pourront pas être convertis.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
    }
}

// MARK: Firmware

struct FirmwareSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Télécharger le firmware").font(.title2.bold())
            Text("Récupère la dernière version du firmware de \(model.device?.modelName ?? "l'appareil") depuis les serveurs Lunii, pour la garder de côté (utile pour revenir en arrière si une mise à jour officielle bloquait les histoires perso). Ton mot de passe n'est pas enregistré.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("E-mail Luniistore", text: $email).textContentType(.username)
            SecureField("Mot de passe", text: $password).textContentType(.password)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Télécharger…") {
                    let p = NSOpenPanel()
                    p.canChooseFiles = false
                    p.canChooseDirectories = true
                    p.canCreateDirectories = true
                    p.prompt = "Enregistrer ici"
                    guard p.runModal() == .OK, let folder = p.url else { return }
                    busy = true
                    error = nil
                    Task {
                        error = await model.downloadFirmware(email: email, password: password, to: folder)
                        busy = false
                        if error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(email.isEmpty || password.isEmpty || busy)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

// MARK: Library inspector

struct LibraryInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let selected = model.libraryItems.filter { model.librarySelection.contains($0.id) }
        if selected.count == 1, let item = selected.first, let id = item.identity {
            let info = model.catalog.info(for: id.uuid)
            let onDevice = model.stories.contains { $0.uuid == id.uuid }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Thumbnail(image: model.thumbnails[id.uuid])
                        .aspectRatio(1, contentMode: .fit)
                        .onAppear { model.loadLibraryThumbnail(item) }
                    Text(model.libraryTitle(item)).font(.title3.bold())
                    if let a = info?.author, !a.isEmpty { Text(a).foregroundStyle(.secondary) }
                    HStack {
                        Button { model.listen(item) } label: { Label("Écouter", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.previewLoading != nil)
                        Button { model.install([model.library.url(of: item)]) } label: { Label("Installer", systemImage: "square.and.arrow.down") }
                            .disabled(model.device == nil || onDevice || model.isBusy)
                    }
                    if onDevice { Label("Déjà sur l'appareil", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout) }
                    Button { model.toggleFavorite(id.uuid) } label: {
                        Label(model.favorites.contains(id.uuid) ? "Favori" : "Ajouter aux favoris",
                              systemImage: model.favorites.contains(id.uuid) ? "star.fill" : "star")
                    }
                    if let sub = info?.subtitle { Text(sub).font(.callout.italic()).foregroundStyle(.secondary) }
                    if let d = info?.description, !d.isEmpty { Text(d).font(.callout).textSelection(.enabled) }
                    Divider()
                    LabeledContent("Source", value: info?.official == true ? "Catalogue officiel" : "Non officielle")
                    if let age = LibraryEntry.age(of: item, info: info) { LabeledContent("Âge", value: "\(age) ans et +") }
                    if let d = info?.duration { LabeledContent("Durée", value: d.storyDuration) }
                    if let t = info?.tellers, !t.isEmpty { LabeledContent("Conteur", value: t.joined(separator: ", ")) }
                    if let a = info?.authors, !a.isEmpty { LabeledContent("Auteur", value: a.joined(separator: ", ")) }
                    LabeledContent("Mode nuit", value: (id.nightMode ?? info?.nightMode ?? false) ? "Oui" : "Non")
                    if let k = info?.keywords, !k.isEmpty {
                        Text(k.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("Format", value: id.format)
                    LabeledContent("Taille", value: bytes(item.size))
                    Text(item.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.library.url(of: item)]) }
                }
                .padding()
            }
        } else if selected.count > 1 {
            ContentUnavailableView("\(selected.count) packs sélectionnés", systemImage: "square.stack")
        } else {
            ContentUnavailableView("Aucune sélection", systemImage: "books.vertical",
                                   description: Text("Choisis un pack pour voir ses détails, ou double-clique pour l'écouter."))
        }
    }
}
