import LuniiKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false
    @State private var showInspector = true

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            DeviceSidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            Group {
                if model.showingPodcasts {
                    PodcastBrowserView()
                } else if model.showingCreator {
                    CreatorView()
                } else if model.showingLibrary {
                    LibraryView()
                } else if let dev = model.device {
                    switch model.tab {
                    case .stories: StoryListView(device: dev)
                    case .collections: CollectionsView(device: dev)
                    case .storage: StorageView(device: dev)
                    case .backups: BackupsView(device: dev)
                    }
                } else {
                    EmptyDeviceView()
                }
            }
            .overlay { if dropTargeted && !model.showingCreator && !model.showingPodcasts { DropHint() } }
            .dropDestination(for: URL.self) { urls, _ in
                guard !model.showingCreator, !model.showingPodcasts else { return false }
                if model.showingLibrary { model.addToLibrary(urls) } else { model.install(urls) }
                return true
            } isTargeted: { dropTargeted = $0 && !model.showingCreator && !model.showingPodcasts && (model.device != nil || model.showingLibrary) }
            .safeAreaInset(edge: .bottom) { if model.job != nil { JobBar() } }
            .inspector(isPresented: Binding(get: { showInspector && !model.showingCreator && !model.showingPodcasts && (model.showingLibrary || model.tab == .stories) }, set: { showInspector = $0 })) {
                Group {
                    if model.showingLibrary { LibraryInspector() } else { StoryInspector() }
                }
                .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
            }
            .overlay {
                if let t = model.previewLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Préparation de l'écoute…").font(.headline)
                        Text(t).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .searchable(text: $model.filter, placement: .toolbar, prompt: searchPrompt)
        .onSubmit(of: .search) { model.searchSubmitted = UUID() }
        .toolbar { toolbar }
        .navigationTitle(model.showingPodcasts ? "Podcasts" : model.showingCreator ? "Mes créations" : model.showingLibrary ? "Bibliothèque" : (model.device?.volumeName ?? "Lunii"))
        .navigationSubtitle(model.showingPodcasts ? "Choisis des épisodes pour en faire une histoire" : model.showingCreator ? "\(model.projects.count) histoire\(model.projects.count > 1 ? "s" : "")"
                            : model.showingLibrary ? "\(model.libraryItems.count) packs" : (model.device.map { "\($0.modelName) · \($0.stories.count) histoires" } ?? ""))
        .alert("Oups", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
            Button("Journal") { model.alert = nil; model.showLog = true }
        } message: { Text(model.alert ?? "") }
        .sheet(isPresented: $model.showNightMode) { if let c = model.device?.config { NightModeSheet(config: c) } }
        .sheet(isPresented: $model.showLost) { LostStoriesSheet() }
        .sheet(isPresented: $model.showLog) { LogSheet() }
        .sheet(item: Binding(get: { model.verifyReport.map(VerifyReport.init) }, set: { if $0 == nil { model.verifyReport = nil } })) { r in
            VerifySheet(report: r.report)
        }
        .sheet(item: $model.simulator) { SimulatorView(source: $0) }
        .sheet(isPresented: $model.showFirmware) { FirmwareSheet() }
    }

    /// One search field for every screen; it says what it searches.
    private var searchPrompt: String {
        if model.showingPodcasts { return "Chercher un podcast" }
        if model.showingCreator { return "Filtrer mes créations" }
        if model.showingLibrary { return "Chercher dans la bibliothèque" }
        return "Filtrer les histoires"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if model.device != nil, !model.showingLibrary, !model.showingCreator, !model.showingPodcasts {
                @Bindable var model = model
                Picker("Vue", selection: $model.tab) {
                    ForEach(DeviceTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { Panels.chooseInstall(model) } label: { Label("Installer", systemImage: "plus") }
                .help("Installer des histoires (ou glisse-dépose les packs dans la fenêtre)")
                .disabled(model.device == nil || model.isBusy)
            if model.device?.supportsNightMode == true {
                Button { model.showNightMode = true } label: {
                    Label("Mode nuit", systemImage: model.device?.config?.nightModeEnabled == true ? "moon.fill" : "sun.max")
                }.help("Réglages du mode nuit")
            }
            Button { model.eject() } label: { Label("Éjecter", systemImage: "eject") }
                .help("Nettoyer et éjecter l'appareil")
                .disabled(model.device == nil || model.isBusy)
            Button { showInspector.toggle() } label: { Label("Détails", systemImage: "sidebar.right") }
        }
    }
}

private struct VerifyReport: Identifiable {
    let id = UUID()
    let report: [UUID: [String]]
}

struct DeviceSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: Binding<URL?>(
            get: { model.showingPodcasts ? AppModel.podcastsTag : model.showingCreator ? AppModel.creatorTag
                   : model.showingLibrary ? AppModel.libraryTag : model.selectedRoot },
            set: { url in
                model.showingPodcasts = url == AppModel.podcastsTag
                model.showingCreator = url == AppModel.creatorTag
                model.showingLibrary = url == AppModel.libraryTag
                if ![AppModel.libraryTag, AppModel.creatorTag, AppModel.podcastsTag].contains(url) { model.selectedRoot = url }
            })) {
            Section("Sur le Mac") {
                Label("Bibliothèque", systemImage: "books.vertical").tag(AppModel.libraryTag)
                Label("Mes créations", systemImage: "wand.and.stars").tag(AppModel.creatorTag)
                Label("Podcasts", systemImage: "antenna.radiowaves.left.and.right").tag(AppModel.podcastsTag)
            }
            Section("Appareils") {
                ForEach(model.devices, id: \.root) { dev in
                    DeviceRow(device: dev).tag(dev.root)
                }
                if model.devices.isEmpty {
                    if model.usbDevices.isEmpty {
                        Text("Aucun appareil").foregroundStyle(.secondary)
                    } else {
                        // Seen on the USB bus but no card mounted: the detail view explains why.
                        ForEach(model.usbDevices, id: \.self) { usb in
                            Label {
                                VStack(alignment: .leading) {
                                    Text(usb.kind.rawValue)
                                    Text(model.diagnosis?.waiting == true ? "montage en cours…" : "carte non montée").font(.caption)
                                }
                            } icon: {
                                Image(systemName: model.diagnosis?.waiting == true ? "cable.connector" : "exclamationmark.triangle")
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Button { Panels.chooseSimulate(model) } label: { Label("Écouter un pack…", systemImage: "play.rectangle") }
                Button { Panels.chooseFolder(model) } label: { Label("Ouvrir un dossier…", systemImage: "folder") }
                HStack(spacing: 4) {
                    if model.catalogRefreshing { ProgressView().controlSize(.mini) }
                    Text("Catalogue : \(model.catalog.officialCount) officielles")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DeviceRow: View {
    let device: Storyteller

    var body: some View {
        let used = Double(device.totalSpace - device.freeSpace), total = Double(max(1, device.totalSpace))
        VStack(alignment: .leading, spacing: 4) {
            Label(device.volumeName, systemImage: device.isFlam ? "flame" : "square.stack.3d.down.forward")
                .font(.headline)
            Text("\(device.modelName) · fw \(device.firmware)").font(.caption).foregroundStyle(.secondary)
            ProgressView(value: used / total)
                .tint(device.freeSpace < 500_000_000 ? .orange : .accentColor)
            Text("\(ByteCountFormatter.string(fromByteCount: device.freeSpace, countStyle: .file)) libres")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct EmptyDeviceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let diagnosis = model.diagnosis
        ContentUnavailableView {
            Label(diagnosis?.title ?? "Branche ta Lunii ou ta Flam", systemImage: icon(for: diagnosis))
        } description: {
            if let diagnosis, !diagnosis.details.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(diagnosis.details, id: \.self) { Text("• \($0)") }
                }
                .frame(maxWidth: 520)
            } else if diagnosis?.waiting == true {
                ProgressView().controlSize(.small).padding(.top, 4)
            } else {
                Text("Elle apparaîtra ici automatiquement. Tu peux aussi essayer un pack sur le Mac avant de l'installer.")
            }
        } actions: {
            switch diagnosis?.action {
            case .openPrivacySettings:
                Button("Ouvrir les réglages de confidentialité") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                }
            case .retry:
                Button("Réessayer") { model.scanDevices() }
            case nil:
                EmptyView()
            }
            Button("Écouter un pack…") { Panels.chooseSimulate(model) }
            Button("Ouvrir un dossier…") { Panels.chooseFolder(model) }
        }
    }

    private func icon(for diagnosis: DeviceDiagnosis?) -> String {
        guard let diagnosis, !diagnosis.waiting else { return "cable.connector" }
        return diagnosis.action == .openPrivacySettings ? "lock.shield" : "exclamationmark.triangle"
    }
}

struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10]))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay { Label("Dépose les packs pour les installer", systemImage: "square.and.arrow.down").font(.title2) }
            .padding(24)
    }
}

struct JobBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let job = model.job {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(job.title).font(.callout.bold()).lineLimit(1)
                        if job.overallCount > 1 { Text("\(job.overallIndex + 1)/\(job.overallCount)").foregroundStyle(.secondary) }
                    }
                    if job.total > 0 {
                        ProgressView(value: Double(job.completed), total: Double(job.total))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(job.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
                Button("Annuler") { model.cancelJob() }
            }
            .padding(12)
            .background(.bar)
        }
    }
}
