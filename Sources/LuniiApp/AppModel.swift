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

@MainActor @Observable
final class AppModel {
    let catalog = StoryCatalog()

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
    private var manualRoots: [URL] = []

    var device: Storyteller? { devices.first { $0.root == selectedRoot } }

    var visibleStories: [DeviceStory] {
        guard !filter.isEmpty else { return stories }
        return stories.filter { title(of: $0.uuid).localizedCaseInsensitiveContains(filter) || $0.uuid.uuidString.localizedCaseInsensitiveContains(filter) }
    }

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scanDevices() }
            })
        }
        // `--open <folder>`: treat a folder as a device (SD card copies, development).
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
            manualRoots.append(URL(fileURLWithPath: args[i + 1]))
        }
        scanDevices()
        Task { await refreshCatalogIfStale() }
    }

    // MARK: Devices

    func scanDevices() {
        let roots = Volumes.storytellers() + manualRoots.filter { Storyteller.isStoryteller($0) }
        var next: [Storyteller] = []
        for root in roots {
            if let existing = devices.first(where: { $0.root == root }) { next.append(existing); continue }
            do {
                next.append(try Storyteller(root: root))
                info("\(next.last!.modelName) détectée : \(root.lastPathComponent)")
            } catch {
                warn("\(root.lastPathComponent) : \(error.localizedDescription)")
            }
        }
        devices = next
        if selectedRoot == nil || !devices.contains(where: { $0.root == selectedRoot }) {
            selectedRoot = devices.first?.root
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
        reloadStories()
        if let b = device?.installBlocker { warn(b) }
    }

    func reloadStories() {
        stories = device?.stories ?? []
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
    func run(_ title: String, _ work: @escaping @Sendable (Storyteller, @escaping ProgressHandler) async throws -> Void) {
        guard let dev = device, job == nil else { return }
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
        }
    }

    func cancelJob() { job?.task?.cancel() }

    // MARK: Actions

    func install(_ urls: [URL]) {
        guard let dev = device else { alert = "Branche d'abord une Lunii ou une Flam."; return }
        if let b = dev.installBlocker { alert = b; return }
        let files = Self.expand(urls)
        guard !files.isEmpty else { alert = "Aucun pack reconnu (zip, 7z, pk, rar…)."; return }
        let catalog = catalog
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
                    try dev.install(pack, catalog: catalog, progress: progress)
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

    func simulate(pack url: URL) {
        Task {
            do {
                let pack = try await Task.detached { try PackReader.open(url) }.value
                guard pack.isPreviewable else { throw StorytellerError.incompatible("Ce pack est chiffré pour un appareil précis : pas d'aperçu possible.") }
                let graph = try pack.graph()
                simulator = SimulatorSource(title: pack.title ?? title(of: pack.uuid), graph: graph) { try pack.plainData($0) }
            } catch {
                self.error("\(url.lastPathComponent) : \(error.localizedDescription)")
            }
        }
    }

    func revealInFinder(_ story: DeviceStory) {
        guard let dev = device else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dev.directory(of: story)])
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
