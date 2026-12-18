import AppKit
import LuniiKit
import Observation
import SwiftUI

struct LogEntry: Identifiable {
    enum Kind { case info, success, warning, error }
    let id = UUID()
    let date = Date()
    let kind: Kind
    let text: String
}

struct Job {
    var title: String
    var detail: String = ""
    var completed = 0
    var total = 0
    var overallIndex = 0
    var overallCount = 1
    var task: Task<Void, Never>?
}

enum Prefs {
    static let libraryFolder = "libraryFolder"
    static let copyToLibrary = "copyToLibrary"
    static let autoBackup = "autoBackup"
    static let backupsToKeep = "backupsToKeep"
    static let normalizeVolume = "normalizeVolume"

    static func register() {
        UserDefaults.standard.register(defaults: [copyToLibrary: true, autoBackup: true, backupsToKeep: 5, normalizeVolume: false])
    }
    static var library: URL {
        UserDefaults.standard.string(forKey: libraryFolder).map { URL(fileURLWithPath: $0) } ?? PackLibrary.defaultFolder
    }
    static var installOptions: InstallOptions { InstallOptions(normalizeVolume: UserDefaults.standard.bool(forKey: normalizeVolume)) }
}

enum DeviceTab: String, CaseIterable, Identifiable {
    case stories = "Histoires", collections = "Collections", storage = "Stockage", backups = "Sauvegardes"
    var id: String { rawValue }
}

@MainActor @Observable
final class AppModel {
    let catalog = StoryCatalog()
    private(set) var library = PackLibrary(folder: Prefs.library)
    private(set) var libraryItems: [LibraryPack] = []
    var showingLibrary = false
    var librarySelection = Set<String>()
    var libraryFilter = LibraryFilter()
    private(set) var favorites: Set<UUID> = Set((UserDefaults.standard.stringArray(forKey: "favorites") ?? []).compactMap(UUID.init(uuidString:)))
    /// Title of the pack being opened for a preview (7z packs take a few seconds).
    var previewLoading: String?
    static let libraryTag = URL(string: "lunii-app://library")!
    static let creatorTag = URL(string: "lunii-app://creator")!
    static let podcastsTag = URL(string: "lunii-app://podcasts")!
    var showingPodcasts = false
    /// Signals the end of a podcast download into a story (a new value each time).
    struct PodcastImport: Equatable { var project: UUID; var stamp = UUID() }
    var podcastImport: PodcastImport?
    /// Changes when Enter is pressed in the toolbar search field.
    var searchSubmitted = UUID()
    /// Podcast catalogs already loaded, by source, and pictures found for Radio France pages.
    var podcastShows: [String: [PodcastShow]] = [:]
    var podcastImages: [String: URL] = (UserDefaults.standard.dictionary(forKey: "podcastImages") as? [String: String] ?? [:])
        .compactMapValues(URL.init(string:)) {
        didSet { UserDefaults.standard.set(podcastImages.mapValues(\.absoluteString), forKey: "podcastImages") }
    }
    // Story creator
    var showingCreator = false
    let projectStore = StoryProjectStore()
    var projects: [StoryProject] = []
    var selectedProjectID: UUID?
    /// Step shown while a created story is being built.
    var creatorBusy: String?
    var tab: DeviceTab = .stories
    private(set) var collections: [StoryCollection] = []
    private(set) var backups: [CardBackup] = []
    var showFirmware = false

    private(set) var devices: [Storyteller] = []
    var selectedRoot: URL? { didSet { if oldValue != selectedRoot { deviceChanged() } } }
    private(set) var stories: [DeviceStory] = []
    var selection = Set<UUID>()
    var filter = ""

    var job: Job?
    var log: [LogEntry] = []
    var alert: String?
    var sizes: [UUID: Int64] = [:]
    var thumbnails: [UUID: NSImage] = [:]
    var catalogRefreshing = false

    // Sheets
    var showNightMode = false
    var showLost = false
    var showLog = false
    var verifyReport: [UUID: [String]]?
    var simulator: SimulatorSource?

    private var observers: [NSObjectProtocol] = []
    private var pendingAutoBackup = Set<URL>()
    private var manualRoots: [URL] = []
    private var usbWatcher: USBStorytellers.Watcher?
    /// Storytellers on the USB bus, mounted or not, and removable volumes macOS won't let us read.
    private(set) var usbDevices: [USBStoryteller] = []
    private(set) var deniedVolumes: [URL] = []
    private var usbFirstSeen: Date?
    private var diagnosisTimer: Task<Void, Never>?
    private var warnedDiagnoses = Set<String>()
    /// Why nothing is usable while something is plugged in (nil when all is well, or nothing is plugged).
    private(set) var diagnosis: DeviceDiagnosis?

    var device: Storyteller? { devices.first { $0.root == selectedRoot } }

    var visibleStories: [DeviceStory] {
        guard !filter.isEmpty else { return stories }
        return stories.filter { title(of: $0.uuid).localizedCaseInsensitiveContains(filter) || $0.uuid.uuidString.localizedCaseInsensitiveContains(filter) }
    }

    init() {
        Prefs.register()
        PackReader.catalog = catalog
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scanDevices() }
            })
        }
        // A storyteller shows up on the bus seconds before its card mounts, and sometimes never mounts
        // (bad cable, another app resetting it, unreadable card): watching USB lets us say so.
        usbWatcher = USBStorytellers.Watcher { [weak self] in
            MainActor.assumeIsolated { self?.scanDevices() }
        }
        // `--open <folder>`: treat a folder as a device (SD card copies, development).
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
            manualRoots.append(URL(fileURLWithPath: args[i + 1]))
        }
        scanDevices()
        if devices.isEmpty { showingLibrary = true }
        projects = projectStore.list()
        Task { await refreshCatalogIfStale() }
        rescanLibrary()
    }

    // MARK: Devices

    func scanDevices() {
        let scan = Volumes.scan()
        let roots = scan.storytellers + manualRoots.filter { Storyteller.isStoryteller($0) }
        var next: [Storyteller] = []
        for root in roots {
            if let existing = devices.first(where: { $0.root == root }) { next.append(existing); continue }
            do {
                next.append(try Storyteller(root: root))
                info("\(next.last!.modelName) détectée : \(root.lastPathComponent)")
                pendingAutoBackup.insert(root)
            } catch {
                warn("\(root.lastPathComponent) : \(error.localizedDescription)")
            }
        }
        devices = next
        if selectedRoot == nil || !devices.contains(where: { $0.root == selectedRoot }) {
            selectedRoot = devices.first?.root
        }
        runAutoBackups()
        deniedVolumes = scan.denied
        refreshUSB()
    }

    /// Keeps the USB view of the world, and the diagnosis, in step with the mounted devices.
    private func refreshUSB() {
        let now = USBStorytellers.attached()
        if now != usbDevices {
            for d in now where !usbDevices.contains(d) { info("\(d.description) vue sur le port USB") }
            usbDevices = now
            if now.isEmpty { usbFirstSeen = nil } else if usbFirstSeen == nil { usbFirstSeen = Date() }
        }
        updateDiagnosis()
    }

    private func updateDiagnosis() {
        diagnosisTimer?.cancel()
        let since = usbFirstSeen.map { Date().timeIntervalSince($0) } ?? 0
        diagnosis = DeviceDiagnosis.make(usb: usbDevices, denied: deniedVolumes, mounted: devices.count, sinceUSB: since)
        guard let d = diagnosis else { return }
        if d.waiting {
            // Come back once the grace period is over: if the card is still not mounted, say why it may be.
            let wait = DeviceDiagnosis.mountGracePeriod - since + 0.5
            diagnosisTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.updateDiagnosis()
            }
        } else if warnedDiagnoses.insert(d.title).inserted {
            warn(d.title)
        }
    }

    /// Backs up newly connected devices once a day (if enabled).
    private func runAutoBackups() {
        guard UserDefaults.standard.bool(forKey: Prefs.autoBackup), job == nil else { return }
        for root in pendingAutoBackup {
            guard let dev = devices.first(where: { $0.root == root }), Volumes.storytellers().contains(root) else {
                pendingAutoBackup.remove(root); continue
            }
            pendingAutoBackup.remove(root)
            if let last = CardBackups.list(serial: dev.serial).first, Calendar.current.isDateInToday(last.date) { continue }
            backup(dev, automatic: true)
            return
        }
    }

    func openFolder(_ url: URL) {
        guard Storyteller.isStoryteller(url) else {
            alert = "Ce dossier n'est ni une Lunii ni une Flam (aucun fichier .md ou .mdf à la racine)."
            return
        }
        if !manualRoots.contains(url) { manualRoots.append(url) }
        scanDevices()
        selectedRoot = url
    }

    private func deviceChanged() {
        selection = []
        sizes = [:]
        if selectedRoot != nil, !showingCreator, !showingPodcasts { showingLibrary = false }
        reloadStories()
        if let b = device?.installBlocker { warn(b) }
    }

    func reloadStories() {
        stories = device?.stories ?? []
        collections = device.map { CollectionStore().load(serial: $0.serial) } ?? []
        backups = CardBackups.list()
        selection = selection.intersection(stories.map(\.uuid))
        loadSizes()
        for s in stories where thumbnails[s.uuid] == nil { loadThumbnail(s) }
    }

    // MARK: Catalog

    func title(of uuid: UUID) -> String { catalog.info(for: uuid)?.title.nonEmpty ?? "Histoire inconnue" }

    func refreshCatalogIfStale() async {
        let date = (try? catalog.paths.officialDB.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if date == nil || Date().timeIntervalSince(date!) > 7 * 86400 { await refreshCatalog(quiet: true) }
    }

    func refreshCatalog(quiet: Bool = false) async {
        catalogRefreshing = true
        defer { catalogRefreshing = false }
        do {
            try await catalog.refreshOfficial()
            if !quiet { success("Catalogue officiel mis à jour : \(catalog.officialCount) histoires.") }
            reloadStories()
        } catch {
            warn("Catalogue officiel indisponible : \(error.localizedDescription)")
        }
    }

    // MARK: Thumbnails & sizes

    private var libraryThumbnailsRequested = Set<UUID>()

    /// Cover of a library pack: catalog image, else the one inside the archive. Cached in the catalog.
    func loadLibraryThumbnail(_ item: LibraryPack) {
        guard let id = item.identity?.uuid, thumbnails[id] == nil, libraryThumbnailsRequested.insert(id).inserted else { return }
        let catalog = catalog, url = library.url(of: item)
        if let d = item.thumbnail, let img = NSImage(data: d) { thumbnails[id] = img; return }
        Task {
            if let data = await catalog.thumbnail(for: id), let img = NSImage(data: data) { thumbnails[id] = img; return }
            // Not downloaded from iCloud: don't fetch a whole pack for its picture.
            guard item.inCloud != true else { return }
            let data = await Task.detached { PackReader.coverImage(url) }.value
            if let data, let img = NSImage(data: data) {
                thumbnails[id] = img
                catalog.storeThumbnail(data, for: id)
            }
        }
    }

    private func loadThumbnail(_ story: DeviceStory) {
        guard let dev = device else { return }
        let catalog = catalog
        Task {
            if let data = await catalog.thumbnail(for: story.uuid), let img = NSImage(data: data) {
                thumbnails[story.uuid] = img
                return
            }
            // Fallback: the story's own title screen.
            let img = await Task.detached { () -> CGImage? in
                guard let g = try? dev.graph(of: story), let path = g.nodes.first?.image,
                      let data = try? dev.readPlain(story, path: path) else { return nil }
                return ImageConverter.cgImage(fromLuniiBitmap: data)
            }.value
            if let img { thumbnails[story.uuid] = NSImage(cgImage: img, size: NSSize(width: 320, height: 240)) }
        }
    }

    private func loadSizes() {
        guard let dev = device else { return }
        let list = stories
        Task {
            let result = await Task.detached { Dictionary(uniqueKeysWithValues: list.map { ($0.uuid, dev.size(of: $0)) }) }.value
            if dev.root == selectedRoot { sizes = result }
        }
    }

    // MARK: Jobs

    var isBusy: Bool { job != nil }

    /// Runs `work` off the main thread with a progress bar, then refreshes the list.
    func run(_ title: String, on target: Storyteller? = nil, _ work: @escaping @Sendable (Storyteller, @escaping ProgressHandler) async throws -> Void) {
        guard let dev = target ?? device, job == nil else { return }
        job = Job(title: title)
        let progress: ProgressHandler = { [weak self] e in
            Task { @MainActor in
                self?.job?.detail = e.message
                self?.job?.completed = e.completed
                self?.job?.total = e.total
            }
        }
        job?.task = Task {
            do {
                try await Task.detached { try await work(dev, progress) }.value
            } catch is CancellationError {
                warn("\(title) : annulé.")
            } catch {
                self.error(error.localizedDescription)
            }
            job = nil
            Volumes.clean(dev.root)
            reloadStories()
            runAutoBackups()
        }
    }

    func cancelJob() { job?.task?.cancel() }

    // MARK: Actions

    func install(_ urls: [URL]) {
        guard let dev = device else { alert = "Branche d'abord une Lunii ou une Flam."; return }
        if let b = dev.installBlocker { alert = b; return }
        let files = Self.expand(urls)
        guard !files.isEmpty else { alert = "Aucun pack reconnu (zip, 7z, pk, rar…)."; return }
        let catalog = catalog, library = library
        let options = Prefs.installOptions, copy = UserDefaults.standard.bool(forKey: Prefs.copyToLibrary)
        if options.normalizeVolume, !AudioConverter.canTranscode {
            alert = "L'harmonisation du volume a besoin de ffmpeg : il est introuvable."
            return
        }
        run(files.count == 1 ? "Installation" : "Installation de \(files.count) packs") { [weak self] dev, progress in
            for (i, url) in files.enumerated() {
                try Task.checkCancellation()
                await MainActor.run {
                    self?.job?.overallIndex = i
                    self?.job?.overallCount = files.count
                    self?.job?.title = "Installation de « \(url.deletingPathExtension().lastPathComponent) »"
                }
                do {
                    let pack = try PackReader.open(url)
                    try dev.install(pack, catalog: catalog, options: options, progress: progress)
                    if copy, !pack.format.isDeviceBound {
                        _ = try? library.add(url, identity: PackIdentity(uuid: pack.uuid, format: pack.format.rawValue, title: pack.title), catalog: catalog)
                    }
                    let name = pack.title ?? catalog.info(for: pack.uuid)?.title ?? url.lastPathComponent
                    await self?.success("Installée : \(name)")
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    await self?.error("\(url.lastPathComponent) : \(error.localizedDescription)")
                }
            }
        }
    }

    /// Files and folders → pack files (folders are searched recursively unless they are a story themselves).
    static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue, (try? PackReader.open(url)) == nil {
                let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                while let f = e?.nextObject() as? URL {
                    if Archive.supportedExtensions.contains(f.pathExtension.lowercased()) { out.append(f) }
                }
            } else {
                out.append(url)
            }
        }
        return out.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func remove(_ ids: Set<UUID>) {
        let list = Array(ids)
        run("Suppression") { dev, p in try dev.remove(list, progress: p) }
    }

    func setHidden(_ ids: Set<UUID>, _ hidden: Bool) {
        perform { try $0.setHidden(Array(ids), hidden: hidden) }
    }

    func setNightMode(_ ids: Set<UUID>, _ on: Bool) {
        perform { try $0.setNightMode(Array(ids), enabled: on) }
    }

    func move(_ m: Storyteller.Move) {
        let sel = selection
        perform { try $0.move(sel, m) }
    }

    func reorder(from source: IndexSet, to destination: Int) {
        var ids = stories.map(\.uuid)
        ids.move(fromOffsets: source, toOffset: destination)
        perform { try $0.reorder(ids) }
    }

    func saveConfig(_ c: LuniiConfig) {
        perform { try $0.saveConfig(c) }
        success("Réglages du mode nuit enregistrés.")
    }

    /// Quick synchronous change (index rewrites are tiny).
    private func perform(_ change: (Storyteller) throws -> Void) {
        guard let dev = device, job == nil else { return }
        do { try change(dev) } catch { self.error(error.localizedDescription) }
        Volumes.clean(dev.root)
        reloadStories()
    }

    func export(_ ids: Set<UUID>, to folder: URL) {
        let list = stories.filter { ids.contains($0.uuid) }
        let catalog = catalog
        run("Export") { [weak self] dev, progress in
            if !catalog.hasOfficialCatalog { try await catalog.refreshOfficial() }
            for s in list {
                try Task.checkCancellation()
                do {
                    let out = try dev.export(s, to: folder, catalog: catalog, progress: progress)
                    await self?.success("Exportée : \(out.lastPathComponent)")
                } catch {
                    await self?.error("\(catalog.info(for: s.uuid)?.title ?? s.uuid.shortID) : \(error.localizedDescription)")
                }
            }
        }
    }

    func verify() {
        run("Vérification") { [weak self] dev, p in
            let report = dev.verifyAll(progress: p)
            await MainActor.run { self?.verifyReport = report }
        }
    }

    func repairAuthorizations() {
        guard let report = verifyReport else { return }
        perform { dev in
            for s in dev.stories where report[s.uuid]?.contains(where: { $0.contains("bt") }) == true {
                try dev.repairAuthorization(s)
            }
        }
        verifyReport = device?.verifyAll()
    }

    func eject() {
        guard let dev = device else { return }
        Task {
            do {
                try await Volumes.eject(dev.root)
                success("\(dev.modelName) éjectée : tu peux la débrancher.")
            } catch {
                self.error("Éjection impossible : \(error.localizedDescription)")
            }
            scanDevices()
        }
    }

    func importKeys(_ url: URL) {
        guard let dev = device else { return }
        do {
            try KeyStore().importDeviceKeys(from: url, serial: dev.serial)
            devices.removeAll { $0.root == dev.root }
            scanDevices()
            deviceChanged()
            success("Clés importées pour \(dev.serial).")
        } catch {
            self.error("Fichier de clés invalide : \(error.localizedDescription)")
        }
    }

    func simulate(_ story: DeviceStory) {
        guard let dev = device else { return }
        do {
            simulator = SimulatorSource(title: title(of: story.uuid), graph: try dev.graph(of: story)) { try dev.readPlain(story, path: $0) }
        } catch {
            self.error("Impossible de lire l'histoire : \(error.localizedDescription)")
        }
    }

    func simulate(pack url: URL, title knownTitle: String? = nil) {
        guard previewLoading == nil else { return }
        previewLoading = knownTitle ?? StoryPack.title(fromFileName: url)
        Task {
            defer { previewLoading = nil }
            do {
                let pack = try await Task.detached { try PackReader.open(url) }.value
                guard pack.isPreviewable else { throw StorytellerError.incompatible("Ce pack est chiffré pour un appareil précis : pas d'aperçu possible.") }
                let graph = try pack.graph()
                simulator = SimulatorSource(title: pack.title ?? title(of: pack.uuid), graph: graph) { path in
                    let data = try pack.plainData(path)
                    // Sounds not yet in MP3 (OGG, FLAC… in STUdio packs) are converted like at install time.
                    if path.hasPrefix("sf/"), !AudioConverter.looksLikeMP3(data), AudioConverter.canTranscode {
                        return try AudioConverter.transcode(data: data, normalize: false)
                    }
                    return data
                }
            } catch {
                self.error("\(url.lastPathComponent) : \(error.localizedDescription)")
            }
        }
    }

    func revealInFinder(_ story: DeviceStory) {
        guard let dev = device else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dev.directory(of: story)])
    }

    // MARK: Library

    func setLibraryFolder(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: Prefs.libraryFolder)
        library = PackLibrary(folder: url)
        libraryItems = library.items
        rescanLibrary()
    }

    func rescanLibrary() {
        let lib = library, catalog = catalog
        libraryItems = lib.items
        Task {
            let items = await Task.detached { lib.scan(catalog: catalog) }.value
            if lib === library { libraryItems = items }
        }
    }

    func addToLibrary(_ urls: [URL]) {
        let lib = library, catalog = catalog
        let files = Self.expand(urls)
        Task {
            var added = 0
            for f in files {
                do { if try await Task.detached(operation: { try lib.add(f, catalog: catalog) }).value != nil { added += 1 } } catch {
                    self.warn("\(f.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            success("\(added) pack(s) ajouté(s) à la bibliothèque.")
            rescanLibrary()
        }
    }

    func libraryTitle(_ item: LibraryPack) -> String {
        item.identity.flatMap { $0.title ?? catalog.info(for: $0.uuid)?.title } ?? StoryPack.title(fromFileName: library.url(of: item))
    }

    func toggleFavorite(_ id: UUID) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        UserDefaults.standard.set(favorites.map(\.uuidString).sorted(), forKey: "favorites")
    }

    /// Library packs with what the filters need, filtered and sorted.
    var libraryEntries: [LibraryEntry] {
        let present = Set(stories.map(\.uuid))
        var all = libraryItems.map { item -> LibraryEntry in
            let info = item.identity.flatMap { catalog.info(for: $0.uuid) }
            return LibraryEntry(item: item, title: libraryTitle(item), info: info, age: LibraryEntry.age(of: item, info: info),
                                onDevice: item.identity.map { present.contains($0.uuid) } ?? false,
                                favorite: item.identity.map { favorites.contains($0.uuid) } ?? false)
        }
        LibraryEntry.markDuplicates(&all)
        return LibraryEntry.sorted(all.filter { $0.matches(libraryFilter, text: filter) },
                                   by: libraryFilter.sort, ascending: libraryFilter.ascending)
    }

    var libraryDuplicateCount: Int {
        var all = libraryItems.map { LibraryEntry(item: $0, title: libraryTitle($0), info: nil, age: nil, onDevice: false, favorite: false) }
        LibraryEntry.markDuplicates(&all)
        return all.filter { $0.duplicate != nil }.count
    }

    /// Moves library packs to the Trash (recoverable from the Finder).
    func trashLibraryItems(_ ids: Set<String>) {
        let urls = libraryItems.filter { ids.contains($0.id) }.map { library.url(of: $0) }
        NSWorkspace.shared.recycle(urls) { [weak self] trashed, error in
            Task { @MainActor in
                guard let self else { return }
                if let error { self.error("Corbeille : \(error.localizedDescription)") }
                self.success("\(trashed.count) pack(s) mis à la corbeille.")
                self.librarySelection.subtract(ids)
                self.rescanLibrary()
            }
        }
    }

    /// Ages present in the library, for the filter chips.
    var libraryAges: [Int] {
        Array(Set(libraryItems.compactMap { item in LibraryEntry.age(of: item, info: item.identity.flatMap { catalog.info(for: $0.uuid) }) })).sorted()
    }

    /// Plays a library pack in the simulator.
    func listen(_ item: LibraryPack) { simulate(pack: library.url(of: item), title: libraryTitle(item)) }

    var libraryUUIDs: Set<UUID> { Set(libraryItems.compactMap { $0.identity?.uuid }) }

    // MARK: Collections

    func saveCollection(_ c: StoryCollection) {
        guard let dev = device else { return }
        var list = collections
        if let i = list.firstIndex(where: { $0.id == c.id }) { list[i] = c } else { list.append(c) }
        do { try CollectionStore().save(list, serial: dev.serial) } catch { self.error(error.localizedDescription) }
        collections = list
    }

    func deleteCollection(_ c: StoryCollection) {
        guard let dev = device else { return }
        let list = collections.filter { $0.id != c.id }
        try? CollectionStore().save(list, serial: dev.serial)
        collections = list
    }

    func apply(_ c: StoryCollection) {
        var missing: [UUID] = []
        perform { missing = try $0.apply(c) }
        success("Collection « \(c.name) » appliquée" + (missing.isEmpty ? "." : " (\(missing.count) histoire(s) plus sur l'appareil)."))
    }

    // MARK: Backups

    func backup(_ dev: Storyteller? = nil, automatic: Bool = false) {
        guard let dev = dev ?? device else { return }
        let keep = max(1, UserDefaults.standard.integer(forKey: Prefs.backupsToKeep))
        run(automatic ? "Sauvegarde automatique" : "Sauvegarde", on: dev) { [weak self] dev, p in
            let b = try CardBackups.create(dev, keep: keep, progress: p)
            await self?.success("Carte sauvegardée (\(b.storyCount) histoires).")
        }
    }

    func restore(_ b: CardBackup) {
        run("Restauration") { [weak self] dev, p in
            try CardBackups.restore(b, to: dev, progress: p)
            await self?.success("Carte restaurée au \(b.date.formatted(date: .abbreviated, time: .shortened)).")
        }
    }

    func transfer(_ b: CardBackup) {
        let catalog = catalog, options = Prefs.installOptions
        run("Transfert des histoires") { [weak self] dev, p in
            let r = try CardBackups.transfer(b, to: dev, catalog: catalog, options: options, progress: p)
            await self?.success("\(r.installed.count) histoire(s) transférée(s), \(r.alreadyThere.count) déjà présente(s).")
            if !r.skippedOfficial.isEmpty {
                await self?.warn("\(r.skippedOfficial.count) histoire(s) officielle(s) à retélécharger depuis l'app Luniistore.")
            }
            for (id, e) in r.failed { await self?.error("\(catalog.info(for: id)?.title ?? id.shortID) : \(e)") }
        }
    }

    func deleteBackup(_ b: CardBackup) {
        do { try CardBackups.delete(b) } catch { self.error(error.localizedDescription) }
        backups = CardBackups.list()
    }

    // MARK: Tools

    func downloadFirmware(email: String, password: String, to folder: URL) async -> String? {
        guard let dev = device else { return "Aucun appareil." }
        do {
            let session = try await Firmware.login(email: email, password: password)
            let files = try await Firmware.download(for: dev, auth: session, to: folder)
            success("Firmware téléchargé : \(files.map(\.lastPathComponent).joined(separator: ", "))")
            NSWorkspace.shared.activateFileViewerSelecting(files)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Log

    func info(_ t: String) { log.append(LogEntry(kind: .info, text: t)) }
    func success(_ t: String) { log.append(LogEntry(kind: .success, text: t)) }
    func warn(_ t: String) { log.append(LogEntry(kind: .warning, text: t)) }
    func error(_ t: String) {
        log.append(LogEntry(kind: .error, text: t))
        alert = t
    }
}

/// What the simulator plays: a graph plus a way to read decrypted files.
struct SimulatorSource: Identifiable {
    let id = UUID()
    let title: String
    let graph: StoryGraph
    let read: (String) throws -> Data
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
