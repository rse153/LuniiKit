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
    @State private var selection = Set<String>()
    @State private var showInstalled = true

    var body: some View {
        let onDevice = Set(model.stories.map(\.uuid))
        let items = model.libraryItems.filter { showInstalled || !($0.identity.map { onDevice.contains($0.uuid) } ?? false) }
        VStack(spacing: 0) {
            HStack {
                Text(model.library.folder.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if model.device != nil { Toggle("Afficher celles déjà installées", isOn: $showInstalled).toggleStyle(.checkbox) }
                Button { NSWorkspace.shared.open(model.library.folder) } label: { Image(systemName: "folder") }.help("Ouvrir dans le Finder")
                Button { model.rescanLibrary() } label: { Image(systemName: "arrow.clockwise") }.help("Relire le dossier")
            }
            .padding(10)
            if model.libraryItems.isEmpty {
                ContentUnavailableView {
                    Label("Bibliothèque vide", systemImage: "books.vertical")
                } description: {
                    Text("Glisse des packs ici pour les ranger sur ton Mac. Tu pourras les remettre sur la Lunii quand tu veux.")
                }
            } else {
                List(items, selection: $selection) { item in
                    LibraryRow(item: item, installed: item.identity.map { onDevice.contains($0.uuid) } ?? false).tag(item.id)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    Button("Installer sur l'appareil") { install(ids) }.disabled(model.device == nil)
                    if ids.count == 1, let item = model.libraryItems.first(where: { ids.contains($0.id) }) {
                        Button("Essayer") { model.simulate(pack: model.library.url(of: item)) }
                        Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.library.url(of: item)]) }
                    }
                } primaryAction: { ids in install(ids) }
            }
            HStack {
                Text("\(model.libraryItems.count) packs · \(bytes(model.libraryItems.reduce(0) { $0 + $1.size }))").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Ajouter des packs…") {
                    let p = NSOpenPanel()
                    p.allowsMultipleSelection = true
                    p.canChooseDirectories = true
                    if p.runModal() == .OK { model.addToLibrary(p.urls) }
                }
                Button("Installer la sélection") { install(selection) }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty || model.device == nil || model.isBusy)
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

struct LibraryRow: View {
    @Environment(AppModel.self) private var model
    let item: LibraryPack
    let installed: Bool

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(image: item.identity.flatMap { model.catalog.cachedThumbnail(for: $0.uuid) }.flatMap(NSImage.init(data:)))
                .frame(width: 48, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.identity.flatMap { $0.title ?? model.catalog.info(for: $0.uuid)?.title } ?? (item.path as NSString).lastPathComponent)
                    .lineLimit(1)
                Text(item.error ?? "\(item.identity?.format ?? "") · \(item.path)")
                    .font(.caption).foregroundStyle(item.error == nil ? Color.secondary : .orange).lineLimit(1)
            }
            Spacer()
            if installed { Label("Sur l'appareil", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundStyle(.green).help("Déjà sur l'appareil") }
            Text(bytes(item.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
        }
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
    @State private var ffmpeg = AudioConverter.ffmpegURL()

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
                LabeledContent("ffmpeg") {
                    if let f = ffmpeg {
                        Label(f.path, systemImage: "checkmark.circle.fill").foregroundStyle(.green).lineLimit(1).truncationMode(.middle)
                    } else if let p = model.ffmpegProgress {
                        ProgressView(value: p).frame(width: 160)
                    } else {
                        Button("Installer ffmpeg") { model.installFFmpeg() }
                    }
                }
                Text("Nécessaire pour les sons qui ne sont pas en MP3 et pour l'harmonisation. Téléchargé depuis ffmpeg.martin-riedl.de (empreinte vérifiée).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .onChange(of: model.ffmpegProgress) { ffmpeg = AudioConverter.ffmpegURL() }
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
