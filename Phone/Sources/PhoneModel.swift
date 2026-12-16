import AVFoundation
import LuniiKit
import Observation
import SwiftUI
import UIKit

/// A long operation on the device (install, deletion), with its progress.
struct PhoneJob {
    var title: String
    var detail = ""
    var completed = 0
    var total = 0
    var index = 0
    var count = 1
    var task: Task<Void, Never>?

    var fraction: Double? {
        guard total > 0 else { return nil }
        return (Double(index) + Double(completed) / Double(total)) / Double(max(count, 1))
    }
}

/// What the simulator plays: a graph plus a way to read decrypted files.
struct SimulatorSource: Identifiable {
    let id = UUID()
    let title: String
    let graph: StoryGraph
    let read: (String) throws -> Data
    /// Called when the simulator closes (releases access to a folder picked in Files).
    var onClose: () -> Void = {}
}

enum PhonePrefs {
    static let bookmark = "deviceBookmark"
    static let normalizeVolume = "normalizeVolume"
    static let libraryBookmark = "libraryBookmark"
    static let copyToLibrary = "copyToLibrary"
    static let favorites = "favorites"
    static let podcastImages = "podcastImages"
}

enum PhoneTab: Hashable { case device, library, creations, podcasts }

@MainActor @Observable
final class PhoneModel {
    let catalog = StoryCatalog()
    private(set) var device: Storyteller?
    private(set) var stories: [DeviceStory] = []
    private(set) var thumbnails: [UUID: UIImage] = [:]
    /// Free / total space of the card, refreshed after each change.
    private(set) var space: (free: Int64, total: Int64) = (0, 0)

    var job: PhoneJob?
    var alert: String?
    var notice: String?
    var simulator: SimulatorSource?
    var previewLoading: String?
    var catalogRefreshing = false
    /// Why the saved device can't be opened right now (unplugged…).
    private(set) var connectionProblem: String?
    var tab: PhoneTab = .device

    // Library (a folder picked in Files, often in iCloud Drive)
    var library: PackLibrary?
    var libraryItems: [LibraryPack] = []
    var libraryFilter = LibraryFilter()
    var librarySearch = ""
    var libraryScanning = false
    var libraryImages: [String: UIImage] = [:]
    var favorites: Set<UUID> = Set((UserDefaults.standard.stringArray(forKey: PhonePrefs.favorites) ?? []).compactMap(UUID.init(uuidString:))) {
        didSet { UserDefaults.standard.set(favorites.map(\.uuidString), forKey: PhonePrefs.favorites) }
    }
    var libraryAccess: URL?

    // Creations
    let projectStore = StoryProjectStore()
    var projects: [StoryProject] = []
    var creatorBusy: String?
    /// The story a podcast download just filled (a new value each time).
    var podcastImport: UUID?
    var projectThumbnails: [UUID: UIImage] = [:]

    // Podcasts
    var podcastShows: [String: [PodcastShow]] = [:]
    var podcastImages: [String: URL] = (UserDefaults.standard.dictionary(forKey: PhonePrefs.podcastImages) as? [String: String] ?? [:])
        .compactMapValues(URL.init(string:)) {
        didSet { UserDefaults.standard.set(podcastImages.mapValues(\.absoluteString), forKey: PhonePrefs.podcastImages) }
    }

    var copyToLibrary: Bool {
        get { access(keyPath: \.copyToLibrary); return UserDefaults.standard.object(forKey: PhonePrefs.copyToLibrary) as? Bool ?? true }
        set { withMutation(keyPath: \.copyToLibrary) { UserDefaults.standard.set(newValue, forKey: PhonePrefs.copyToLibrary) } }
    }

    var normalizeVolume: Bool {
        get { access(keyPath: \.normalizeVolume); return UserDefaults.standard.bool(forKey: PhonePrefs.normalizeVolume) }
        set { withMutation(keyPath: \.normalizeVolume) { UserDefaults.standard.set(newValue, forKey: PhonePrefs.normalizeVolume) } }
    }

    /// The device root currently under security-scoped access.
    private var accessedRoot: URL?

    var hasSavedDevice: Bool { UserDefaults.standard.data(forKey: PhonePrefs.bookmark) != nil }

    init() {
        PackReader.catalog = catalog
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        projects = projectStore.list()
        openSavedLibrary()
        #if DEBUG && targetEnvironment(simulator)
        // `--open <folder>`: a copy of an SD card on the Mac, for trying the app in the simulator.
        let args = ProcessInfo.processInfo.arguments
        // `--library <folder>`, `--tab <name>`: a library folder on the Mac and the tab to show first.
        if let i = args.firstIndex(of: "--library"), i + 1 < args.count { useLibrary(URL(fileURLWithPath: args[i + 1])) }
        if let i = args.firstIndex(of: "--tab"), i + 1 < args.count {
            tab = ["library": .library, "creations": .creations, "podcasts": .podcasts][args[i + 1]] ?? .device
        }
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count, let dev = try? Storyteller(root: URL(fileURLWithPath: args[i + 1])) {
            attach(dev)
        } else {
            reconnect()
        }
        #else
        reconnect()
        #endif
        Task { await refreshCatalogIfStale() }
    }

    // MARK: Device

    func title(of uuid: UUID) -> String {
        let t = catalog.info(for: uuid)?.title ?? ""
        return t.isEmpty ? "Histoire inconnue" : t
    }

    /// The folder picked in Files: must be the card's root (where the `.md` / `.mdf` file is).
    func choose(folder url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        guard Storyteller.isStoryteller(url) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            alert = "Ce dossier n'est ni une Lunii ni une Flam. Choisis la racine de la carte : le dossier qui contient le fichier .md (ou .mdf pour une Flam)."
            return
        }
        do {
            let device = try Storyteller(root: url)
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: PhonePrefs.bookmark)
            release()
            accessedRoot = scoped ? url : nil
            attach(device)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            alert = error.localizedDescription
        }
    }

    /// Opens the saved device again (at launch, when the app comes back, after plugging the card).
    func reconnect() {
        guard job == nil else { return }
        if let dev = device {
            if Storyteller.isStoryteller(dev.root) { return }
            detach(problem: "Ta \(dev.modelName) n'est plus accessible. Rebranche-la puis touche « Réessayer ».")
            return
        }
        guard let data = UserDefaults.standard.data(forKey: PhonePrefs.bookmark) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            connectionProblem = "Ta Lunii n'est pas branchée. Branche-la avec un câble USB-C, puis touche « Réessayer »."
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        guard Storyteller.isStoryteller(url), let dev = try? Storyteller(root: url) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            connectionProblem = "Ta Lunii n'est pas accessible. Vérifie qu'elle est branchée et visible dans l'app Fichiers, puis touche « Réessayer »."
            return
        }
        if stale, let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: PhonePrefs.bookmark)
        }
        release()
        accessedRoot = scoped ? url : nil
        attach(dev)
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: PhonePrefs.bookmark)
        detach(problem: nil)
    }

    /// The same device opened again (after importing its keys…).
    func replaceDevice(_ dev: Storyteller) { attach(dev) }

    private func attach(_ dev: Storyteller) {
        device = dev
        connectionProblem = nil
        thumbnails = [:]
        reloadStories()
        if let b = dev.installBlocker { alert = b }
    }

    private func detach(problem: String?) {
        device = nil
        stories = []
        thumbnails = [:]
        release()
        connectionProblem = problem
    }

    private func release() {
        accessedRoot?.stopAccessingSecurityScopedResource()
        accessedRoot = nil
    }

    func reloadStories() {
        guard let dev = device else { stories = []; return }
        stories = dev.stories
        space = (dev.freeSpace, dev.totalSpace)
        for s in stories where thumbnails[s.uuid] == nil { loadThumbnail(s) }
    }

    // MARK: Catalog & thumbnails

    func refreshCatalogIfStale() async {
        let date = (try? catalog.paths.officialDB.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if date == nil || Date().timeIntervalSince(date!) > 7 * 86400 { await refreshCatalog(quiet: true) }
    }

    func refreshCatalog(quiet: Bool = false) async {
        catalogRefreshing = true
        defer { catalogRefreshing = false }
        do {
            try await catalog.refreshOfficial()
            if !quiet { notice = "Catalogue officiel mis à jour : \(catalog.officialCount) histoires." }
            thumbnails = [:]
            reloadStories()
        } catch {
            if !quiet { alert = "Catalogue officiel indisponible : \(error.localizedDescription)" }
        }
    }

    private func loadThumbnail(_ story: DeviceStory) {
        guard let dev = device else { return }
        let catalog = catalog
        Task {
            if let data = await catalog.thumbnail(for: story.uuid), let img = UIImage(data: data) {
                thumbnails[story.uuid] = img
                return
            }
            // Fallback: the story's own title screen.
            let img = await Task.detached { () -> CGImage? in
                guard let g = try? dev.graph(of: story), let path = g.nodes.first?.image,
                      let data = try? dev.readPlain(story, path: path) else { return nil }
                return ImageConverter.cgImage(fromLuniiBitmap: data)
            }.value
            if let img { thumbnails[story.uuid] = UIImage(cgImage: img) }
        }
    }

    func size(of story: DeviceStory) async -> Int64 {
        guard let dev = device else { return 0 }
        return await Task.detached { dev.size(of: story) }.value
    }

    // MARK: Jobs

    /// Runs `work` off the main thread with a progress bar; the screen stays on and iOS gives the app
    /// time to finish if it goes to the background.
    func run(_ title: String, _ work: @escaping @Sendable (Storyteller, JobReporter) async throws -> Void) {
        guard let dev = device, job == nil else { return }
        job = PhoneJob(title: title)
        let reporter = JobReporter(model: self)
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask(withName: title)
        let worker = Task.detached { try await work(dev, reporter) }
        job?.task = Task {
            do {
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            } catch is CancellationError {
                alert = "\(title) : annulé."
            } catch {
                alert = error.localizedDescription
            }
            job = nil
            UIApplication.shared.isIdleTimerDisabled = false
            UIApplication.shared.endBackgroundTask(background)
            Volumes.clean(dev.root)
            reloadStories()
            if library != nil { reloadLibraryItems() }
        }
    }

    func cancelJob() { job?.task?.cancel() }

    fileprivate func report(_ e: ProgressEvent) {
        job?.detail = e.message
        job?.completed = e.completed
        job?.total = e.total
    }

    fileprivate func report(index: Int, count: Int, title: String) {
        job?.index = index
        job?.count = count
        job?.title = title
        job?.completed = 0
        job?.total = 0
    }

    fileprivate func collect(_ errors: [String], installed: [String]) {
        if !errors.isEmpty {
            alert = (installed.isEmpty ? "" : "Installée(s) : \(installed.joined(separator: ", ")).\n\n") + errors.joined(separator: "\n\n")
        } else if !installed.isEmpty {
            notice = installed.count == 1 ? "« \(installed[0]) » est installée." : "\(installed.count) histoires installées."
        }
    }

    // MARK: Actions

    /// Installs packs picked in Files (zip, 7z, STUdio folders…), or library packs (`fromLibrary`:
    /// downloaded from iCloud first when needed).
    func install(_ urls: [URL], fromLibrary: [LibraryPack] = []) {
        guard let dev = device else {
            alert = "Branche ta Lunii et choisis-la dans l'onglet « Ma Lunii » d'abord."
            tab = .device
            return
        }
        if let b = dev.installBlocker { alert = b; return }
        let catalog = catalog
        let options = InstallOptions(normalizeVolume: normalizeVolume)
        let lib = library
        let keep = fromLibrary.isEmpty && copyToLibrary ? lib : nil
        let urls = fromLibrary.isEmpty ? urls : fromLibrary.compactMap { lib?.url(of: $0) }
        let items = Dictionary(fromLibrary.compactMap { item in lib.map { ($0.url(of: item).path, item) } }, uniquingKeysWith: { a, _ in a })
        run(urls.count == 1 ? "Installation" : "Installation de \(urls.count) packs") { dev, reporter in
            var installed: [String] = [], errors: [String] = []
            for (i, url) in urls.enumerated() {
                try Task.checkCancellation()
                await reporter.step(i, of: urls.count, "Installation de « \(StoryPack.title(fromFileName: url)) »")
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    var local = url
                    if let item = items[url.path], let lib { local = try lib.localURL(of: item, progress: reporter.progress) }
                    let pack = try PackReader.open(local)
                    try dev.install(pack, catalog: catalog, options: options, progress: reporter.progress)
                    installed.append(pack.title ?? catalog.info(for: pack.uuid)?.title ?? StoryPack.title(fromFileName: url))
                    // Packs installed from Files are kept in the library too (unless already there).
                    if let keep, keep.item(for: pack.uuid) == nil { _ = try? keep.add(url, catalog: catalog) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    errors.append("\(url.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            await reporter.done(errors: errors, installed: installed)
        }
    }

    func remove(_ ids: [UUID]) {
        run("Suppression") { dev, reporter in try dev.remove(ids, progress: reporter.progress) }
    }

    /// Quick synchronous change (index rewrites are tiny).
    private func perform(_ change: (Storyteller) throws -> Void) {
        guard let dev = device, job == nil else { return }
        do { try change(dev) } catch { alert = error.localizedDescription }
        reloadStories()
    }

    func setHidden(_ id: UUID, _ hidden: Bool) { perform { try $0.setHidden([id], hidden: hidden) } }
    func setNightMode(_ id: UUID, _ on: Bool) { perform { try $0.setNightMode([id], enabled: on) } }

    func reorder(from source: IndexSet, to destination: Int) {
        var ids = stories.map(\.uuid)
        ids.move(fromOffsets: source, toOffset: destination)
        stories = stories.sorted { ids.firstIndex(of: $0.uuid)! < ids.firstIndex(of: $1.uuid)! } // immediate feedback
        perform { try $0.reorder(ids) }
    }

    func saveConfig(_ c: LuniiConfig) {
        perform { try $0.saveConfig(c) }
        notice = "Réglages du mode nuit enregistrés."
    }

    // MARK: Simulator

    func simulate(_ story: DeviceStory) {
        guard let dev = device else { return }
        do {
            simulator = SimulatorSource(title: title(of: story.uuid), graph: try dev.graph(of: story)) { try dev.readPlain(story, path: $0) }
        } catch {
            alert = "Impossible de lire l'histoire : \(error.localizedDescription)"
        }
    }

    /// Opens a pack picked in Files (not installed) in the simulator.
    func simulate(pack url: URL) {
        guard previewLoading == nil else { return }
        previewLoading = StoryPack.title(fromFileName: url)
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            defer { previewLoading = nil }
            do {
                let pack = try await Task.detached { try PackReader.open(url) }.value
                guard pack.isPreviewable else {
                    throw StorytellerError.incompatible("Ce pack est chiffré pour un appareil précis : pas d'aperçu possible.")
                }
                let graph = try pack.graph()
                simulator = SimulatorSource(title: pack.title ?? title(of: pack.uuid), graph: graph, read: { path in
                    let data = try pack.plainData(path)
                    // Sounds not yet in MP3 (WAV, FLAC… in STUdio packs) are converted like at install time.
                    if path.hasPrefix("sf/"), !AudioConverter.looksLikeMP3(data) {
                        return try AudioConverter.transcode(data: data, normalize: false)
                    }
                    return data
                }, onClose: { if scoped { url.stopAccessingSecurityScopedResource() } })
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                alert = "\(url.lastPathComponent) : \(error.localizedDescription)"
            }
        }
    }
}

/// Hands progress from a background job to the model, on the main actor.
struct JobReporter: Sendable {
    weak let model: PhoneModel?

    init(model: PhoneModel) { self.model = model }

    var progress: ProgressHandler {
        let model = model
        return { e in Task { @MainActor in model?.report(e) } }
    }

    func step(_ index: Int, of count: Int, _ title: String) async {
        await MainActor.run { model?.report(index: index, count: count, title: title) }
    }

    func done(errors: [String], installed: [String]) async {
        await MainActor.run { model?.collect(errors, installed: installed) }
    }
}
