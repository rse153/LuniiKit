import LuniiKit
import SwiftUI
import UniformTypeIdentifiers

/// The Lunii's tools: collections, space, check, lost stories, backups, keys.
struct DeviceToolsView: View {
    @Environment(PhoneModel.self) private var model
    @State private var importingKeys = false

    var body: some View {
        List {
            Section {
                NavigationLink { CollectionsView() } label: { Label("Collections", systemImage: "rectangle.stack") }
                NavigationLink { SpaceView() } label: { Label("Espace et doublons", systemImage: "chart.pie") }
                NavigationLink { CheckView() } label: { Label("Vérifier la carte", systemImage: "checkmark.seal") }
                NavigationLink { BackupsView() } label: { Label("Sauvegardes", systemImage: "clock.arrow.circlepath") }
            }
            if model.device?.installBlocker != nil {
                Section {
                    Button { importingKeys = true } label: { Label("Importer les clés de cette Lunii…", systemImage: "key") }
                } footer: {
                    Text("Les Lunii v3 demandent un fichier de clés propre à l'appareil pour installer des histoires.")
                }
            }
        }
        .navigationTitle("Outils")
        .fileImporter(isPresented: $importingKeys, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { model.importKeys(url) }
        }
    }
}

extension PhoneModel {
    func importKeys(_ url: URL) {
        guard let dev = device else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try KeyStore().importDeviceKeys(from: url, serial: dev.serial)
            if let fresh = try? Storyteller(root: dev.root) { replaceDevice(fresh) }
            notice = "Clés importées pour \(dev.serial)."
        } catch {
            alert = "Fichier de clés invalide : \(error.localizedDescription)"
        }
    }

    /// Runs a job on the device (progress overlay), then calls `done` on the main actor.
    func deviceJob(_ title: String, _ work: @escaping @Sendable (Storyteller, @escaping ProgressHandler) throws -> String?) {
        guard device != nil else { return }
        run(title) { dev, reporter in
            let message = try work(dev, reporter.progress)
            if let message { await MainActor.run { self.notice = message } }
        }
    }
}

// MARK: Collections

struct CollectionsView: View {
    @Environment(PhoneModel.self) private var model
    @State private var collections: [StoryCollection] = []
    @State private var editing: StoryCollection?

    var body: some View {
        List {
            Section {
                ForEach(collections) { c in
                    HStack {
                        Label(c.name, systemImage: c.symbol)
                        Spacer()
                        Text("\(c.stories.count)").foregroundStyle(.secondary)
                        Button("Appliquer") { apply(c) }.buttonStyle(.borderedProminent).controlSize(.small)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { editing = c }
                }
                .onDelete { offsets in
                    collections.remove(atOffsets: offsets)
                    save()
                }
            } footer: {
                Text("Une collection montre seulement certaines histoires sur la Lunii (les autres sont cachées, pas effacées). Pratique pour « Le soir », « Les vacances » ou un enfant.")
            }
            Section {
                Button {
                    guard let dev = model.device else { return }
                    editing = dev.currentCollection(named: "Nouvelle collection")
                } label: { Label("Nouvelle collection (histoires visibles)", systemImage: "plus") }
            }
        }
        .navigationTitle("Collections")
        .onAppear { load() }
        .sheet(item: $editing) { c in
            CollectionEditor(collection: c) { updated in
                if let i = collections.firstIndex(where: { $0.id == updated.id }) { collections[i] = updated } else { collections.append(updated) }
                save()
            }
        }
    }

    private func load() {
        guard let dev = model.device else { return }
        collections = CollectionStore().load(serial: dev.serial)
    }

    private func save() {
        guard let dev = model.device else { return }
        do { try CollectionStore().save(collections, serial: dev.serial) } catch { model.alert = error.localizedDescription }
    }

    private func apply(_ c: StoryCollection) {
        guard let dev = model.device else { return }
        do {
            let missing = try dev.apply(c)
            model.reloadStories()
            model.notice = "Collection « \(c.name) » appliquée" + (missing.isEmpty ? "." : " (\(missing.count) histoire(s) ne sont plus sur la Lunii).")
        } catch {
            model.alert = error.localizedDescription
        }
    }
}

struct CollectionEditor: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var collection: StoryCollection
    let save: (StoryCollection) -> Void

    private static let symbols = ["star", "moon.stars", "sun.max", "car", "airplane", "heart", "leaf", "pawprint", "book", "music.note"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nom", text: $collection.name)
                    Picker("Icône", selection: $collection.symbol) {
                        ForEach(Self.symbols, id: \.self) { Image(systemName: $0).tag($0) }
                    }
                    .pickerStyle(.navigationLink)
                }
                Section("Histoires (\(collection.stories.count))") {
                    ForEach(model.stories) { s in
                        Toggle(model.title(of: s.uuid), isOn: Binding(
                            get: { collection.stories.contains(s.uuid) },
                            set: { on in
                                if on { collection.stories.append(s.uuid) } else { collection.stories.removeAll { $0 == s.uuid } }
                            }))
                    }
                }
            }
            .navigationTitle(collection.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { save(collection); dismiss() }.disabled(collection.name.isEmpty) }
            }
        }
    }
}

// MARK: Space

struct SpaceView: View {
    @Environment(PhoneModel.self) private var model
    @State private var report: CardReport?

    var body: some View {
        List {
            if let r = report {
                Section {
                    let total = Double(max(r.total, 1))
                    GeometryReader { g in
                        HStack(spacing: 0) {
                            Rectangle().fill(.blue).frame(width: g.size.width * Double(r.storiesSize - r.hiddenSize) / total)
                            Rectangle().fill(.indigo.opacity(0.5)).frame(width: g.size.width * Double(r.hiddenSize) / total)
                            Rectangle().fill(.gray).frame(width: g.size.width * Double(r.otherSize) / total)
                            Rectangle().fill(.secondary.opacity(0.15))
                        }
                    }
                    .frame(height: 14)
                    .clipShape(Capsule())
                    LabeledContent("Histoires visibles", value: bytes(r.storiesSize - r.hiddenSize))
                    LabeledContent("Histoires cachées", value: bytes(r.hiddenSize))
                    LabeledContent("Système et autres", value: bytes(r.otherSize))
                    LabeledContent("Libre", value: bytes(r.free))
                }
                if !r.duplicates.isEmpty {
                    Section("Doublons (même titre)") {
                        ForEach(Array(r.duplicates.enumerated()), id: \.offset) { _, group in
                            VStack(alignment: .leading) {
                                Text(group[0].title)
                                Text(group.map { bytes($0.size) }.joined(separator: " + ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !r.unprotected.isEmpty {
                    Section {
                        ForEach(r.unprotected) { e in LabeledContent(e.title, value: bytes(e.size)) }
                    } header: {
                        Text("Seulement sur la Lunii")
                    } footer: {
                        Text("Ni dans la bibliothèque, ni dans une sauvegarde : si la carte lâche, ces histoires sont perdues.")
                    }
                }
                Section("Les plus grosses") {
                    ForEach(r.entries.prefix(15)) { e in
                        LabeledContent(e.title, value: bytes(e.size))
                    }
                }
            } else {
                HStack { ProgressView(); Text("Calcul…") }
            }
        }
        .navigationTitle("Espace")
        .task {
            guard let dev = model.device else { return }
            let catalog = model.catalog, lib = model.library
            report = await Task.detached {
                CardReport(device: dev, catalog: catalog, library: lib, backup: CardBackups.list(serial: dev.serial).first)
            }.value
        }
    }

    private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

// MARK: Check

struct CheckView: View {
    @Environment(PhoneModel.self) private var model
    @State private var problems: [UUID: [String]]?
    @State private var lost: [Storyteller.LostStory] = []
    @State private var checking = false

    var body: some View {
        List {
            Section {
                Button { check() } label: { Label(checking ? "Vérification…" : "Vérifier toutes les histoires", systemImage: "checkmark.seal") }
                    .disabled(checking)
            } footer: {
                Text("Lit chaque histoire pour trouver les fichiers manquants ou abîmés.")
            }
            if let problems {
                if problems.isEmpty {
                    Section { Label("Rien à signaler", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                } else {
                    Section("Problèmes") {
                        ForEach(problems.keys.sorted { model.title(of: $0) < model.title(of: $1) }, id: \.self) { id in
                            VStack(alignment: .leading) {
                                Text(model.title(of: id))
                                ForEach(problems[id] ?? [], id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                            }
                        }
                        if problems.values.contains(where: { $0.contains { $0.contains("bt") } }) {
                            Button("Réparer les autorisations") { repair() }
                        }
                    }
                }
            }
            if !lost.isEmpty {
                Section {
                    ForEach(lost) { l in
                        VStack(alignment: .leading) {
                            Text(model.catalog.info(for: l.uuid)?.title ?? l.uuid.uuidString)
                            Text(ByteCountFormatter.string(fromByteCount: l.size, countStyle: .file) + (l.problems.isEmpty ? " · récupérable" : " · " + l.problems.joined(separator: ", ")))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("Récupérer les histoires valides") { recover() }
                    Button("Effacer ces dossiers", role: .destructive) { deleteLost() }
                } header: {
                    Text("Histoires perdues")
                } footer: {
                    Text("Des dossiers d'histoires présents sur la carte mais absents de la liste de la Lunii (après une installation interrompue, par exemple).")
                }
            }
        }
        .navigationTitle("Vérifier")
        .onAppear { refreshLost() }
    }

    private func check() {
        guard let dev = model.device else { return }
        checking = true
        Task {
            problems = await Task.detached { dev.verifyAll() }.value
            checking = false
        }
    }

    private func repair() {
        guard let dev = model.device, let p = problems else { return }
        do {
            for s in dev.stories where p[s.uuid]?.contains(where: { $0.contains("bt") }) == true { try dev.repairAuthorization(s) }
            check()
        } catch { model.alert = error.localizedDescription }
    }

    private func refreshLost() {
        guard let dev = model.device else { return }
        lost = dev.lostStories(catalog: model.catalog)
    }

    private func recover() {
        guard let dev = model.device else { return }
        do {
            let n = try dev.recover(lost)
            model.reloadStories()
            model.notice = "\(n) histoire(s) récupérée(s)."
        } catch { model.alert = error.localizedDescription }
        refreshLost()
    }

    private func deleteLost() {
        guard let dev = model.device else { return }
        do {
            let freed = try dev.deleteLost(lost)
            model.notice = "\(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)) libérés."
        } catch { model.alert = error.localizedDescription }
        refreshLost()
    }
}

// MARK: Backups

struct BackupsView: View {
    @Environment(PhoneModel.self) private var model
    @State private var backups: [CardBackup] = []
    @State private var confirm: (CardBackup, Action)?

    enum Action { case restore, transfer, delete }

    var body: some View {
        List {
            Section {
                Button { backup() } label: { Label("Sauvegarder la carte maintenant", systemImage: "externaldrive.badge.plus") }
            } footer: {
                Text("Copie toute la carte sur l'iPhone (plusieurs Go) : elle pourra être restaurée sur cette Lunii, ou ses histoires transférées sur une autre. Les 2 plus récentes sont gardées.")
            }
            Section {
                if backups.isEmpty { Text("Aucune sauvegarde sur cet iPhone.").foregroundStyle(.secondary) }
                ForEach(backups) { b in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(b.date.formatted(date: .abbreviated, time: .shortened))
                        Text("\(b.model) · \(b.serial) · \(b.storyCount) histoires").font(.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button(role: .destructive) { confirm = (b, .delete) } label: { Label("Supprimer", systemImage: "trash") }
                    }
                    .contextMenu {
                        if b.serial == model.device?.serial {
                            Button { confirm = (b, .restore) } label: { Label("Restaurer sur cette Lunii", systemImage: "arrow.uturn.backward") }
                        }
                        Button { confirm = (b, .transfer) } label: { Label("Transférer ses histoires ici", systemImage: "arrow.right.doc.on.clipboard") }
                        Button(role: .destructive) { confirm = (b, .delete) } label: { Label("Supprimer", systemImage: "trash") }
                    }
                }
            } header: {
                Text("Sauvegardes")
            } footer: {
                if !backups.isEmpty { Text("Maintiens une sauvegarde pour la restaurer ou transférer ses histoires.") }
            }
        }
        .navigationTitle("Sauvegardes")
        .onAppear { backups = CardBackups.list() }
        .onChange(of: model.job == nil) { _, idle in if idle { backups = CardBackups.list() } }
        .confirmationDialog(title, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            Button(confirmLabel, role: confirm?.1 == .transfer ? nil : .destructive) { perform() }
        } message: {
            switch confirm?.1 {
            case .restore: Text("Les histoires installées depuis seront retirées.")
            case .transfer: Text("Les histoires officielles ne sont pas copiées : elles se retéléchargent depuis l'app Luniistore.")
            default: Text("")
            }
        }
    }

    private var title: String {
        switch confirm?.1 {
        case .restore: "Remettre la carte comme au \(confirm!.0.date.formatted(date: .abbreviated, time: .shortened)) ?"
        case .transfer: "Installer ici les histoires de cette sauvegarde ?"
        case .delete: "Supprimer cette sauvegarde ?"
        case nil: ""
        }
    }

    private var confirmLabel: String {
        switch confirm?.1 {
        case .restore: "Restaurer"
        case .transfer: "Transférer"
        default: "Supprimer"
        }
    }

    private func backup() {
        model.deviceJob("Sauvegarde") { dev, p in
            let b = try CardBackups.create(dev, keep: 2, progress: p)
            return "Carte sauvegardée (\(b.storyCount) histoires)."
        }
    }

    private func perform() {
        guard let (b, action) = confirm else { return }
        confirm = nil
        switch action {
        case .delete:
            try? CardBackups.delete(b)
            backups = CardBackups.list()
        case .restore:
            model.deviceJob("Restauration") { dev, p in
                try CardBackups.restore(b, to: dev, progress: p)
                return "Carte restaurée."
            }
        case .transfer:
            let catalog = model.catalog, options = InstallOptions(normalizeVolume: model.normalizeVolume)
            model.deviceJob("Transfert des histoires") { dev, p in
                let r = try CardBackups.transfer(b, to: dev, catalog: catalog, options: options, progress: p)
                var msg = "\(r.installed.count) histoire(s) transférée(s), \(r.alreadyThere.count) déjà présente(s)."
                if !r.skippedOfficial.isEmpty { msg += " \(r.skippedOfficial.count) officielle(s) à retélécharger depuis l'app Luniistore." }
                if !r.failed.isEmpty { msg += " \(r.failed.count) échec(s)." }
                return msg
            }
        }
    }
}
