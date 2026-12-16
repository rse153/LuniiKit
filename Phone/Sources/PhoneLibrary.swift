import LuniiKit
import SwiftUI
import UIKit

/// The library on the iPhone: a folder picked in Files (iCloud Drive, shared or not, or "On My iPhone").
extension PhoneModel {
    var hasLibrary: Bool { library != nil }

    /// Name shown for the library folder ("Lunii" in iCloud Drive…).
    var libraryName: String { library?.folder.lastPathComponent ?? "" }

    func openSavedLibrary() {
        guard let data = UserDefaults.standard.data(forKey: PhonePrefs.libraryBookmark) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        useLibrary(url)
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: PhonePrefs.libraryBookmark)
        }
    }

    /// The folder picked in Files becomes the library.
    func chooseLibrary(_ url: URL) {
        // The bookmark must be made while the folder is accessible.
        guard url.startAccessingSecurityScopedResource() else {
            alert = "Lunii n'a pas accès à ce dossier."
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: PhonePrefs.libraryBookmark)
        } catch {
            alert = "Impossible de mémoriser ce dossier : \(error.localizedDescription)"
        }
        useLibrary(url)
    }

    func forgetLibrary() {
        UserDefaults.standard.removeObject(forKey: PhonePrefs.libraryBookmark)
        libraryAccess?.stopAccessingSecurityScopedResource()
        libraryAccess = nil
        library = nil
        libraryItems = []
        libraryImages = [:]
    }

    func useLibrary(_ url: URL) {
        libraryAccess?.stopAccessingSecurityScopedResource()
        libraryAccess = url.startAccessingSecurityScopedResource() ? url : nil
        let lib = PackLibrary(folder: url)
        library = lib
        libraryImages = [:]
        libraryItems = lib.items
        rescanLibrary()
    }

    /// Lists the folder again (packs still in iCloud are listed without being downloaded).
    func rescanLibrary() {
        guard let lib = library, !libraryScanning else { return }
        libraryScanning = true
        let catalog = catalog
        Task {
            let items = await Task.detached { lib.scan(catalog: catalog) }.value
            libraryItems = items
            libraryScanning = false
        }
    }

    func reloadLibraryItems() { libraryItems = library?.items ?? [] }

    func libraryTitle(_ item: LibraryPack) -> String {
        if let id = item.identity {
            if let t = catalog.info(for: id.uuid)?.title, !t.isEmpty { return t }
            if let t = id.title, !t.isEmpty { return t }
        }
        return StoryPack.title(fromFileName: URL(fileURLWithPath: item.path))
    }

    var libraryEntries: [LibraryEntry] {
        let present = Set(stories.map(\.uuid))
        var all = libraryItems.map { item -> LibraryEntry in
            let info = item.identity.flatMap { catalog.info(for: $0.uuid) }
            return LibraryEntry(item: item, title: libraryTitle(item), info: info, age: LibraryEntry.age(of: item, info: info),
                                onDevice: item.identity.map { present.contains($0.uuid) } ?? false,
                                favorite: item.identity.map { favorites.contains($0.uuid) } ?? false)
        }
        LibraryEntry.markDuplicates(&all)
        return LibraryEntry.sorted(all.filter { $0.matches(libraryFilter, text: librarySearch) },
                                   by: libraryFilter.sort, ascending: libraryFilter.ascending)
    }

    var libraryAges: [Int] {
        Array(Set(libraryItems.compactMap { item in LibraryEntry.age(of: item, info: item.identity.flatMap { catalog.info(for: $0.uuid) }) })).sorted()
    }

    var libraryDuplicateCount: Int {
        var all = libraryItems.map { LibraryEntry(item: $0, title: libraryTitle($0), info: nil, age: nil, onDevice: false, favorite: false) }
        LibraryEntry.markDuplicates(&all)
        return all.filter { $0.duplicate != nil }.count
    }

    func toggleFavorite(_ id: UUID) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
    }

    /// Cover of a library pack: from the shared index, else the official catalog.
    func loadLibraryImage(_ item: LibraryPack) {
        guard libraryImages[item.id] == nil else { return }
        if let d = item.thumbnail, let img = UIImage(data: d) ?? ImageConverter.cgImage(fromLuniiBitmap: d).map(UIImage.init(cgImage:)) {
            libraryImages[item.id] = img
            return
        }
        guard let id = item.identity?.uuid else { return }
        let catalog = catalog
        Task {
            if let data = await catalog.thumbnail(for: id), let img = UIImage(data: data) { libraryImages[item.id] = img }
        }
    }

    func installFromLibrary(_ items: [LibraryPack]) {
        install([], fromLibrary: items)
    }

    /// Plays a library pack in the simulator (downloads it from iCloud first if needed).
    func listen(_ item: LibraryPack) {
        guard let lib = library, previewLoading == nil else { return }
        previewLoading = libraryTitle(item)
        Task {
            do {
                let url = try await Task.detached { try lib.localURL(of: item) }.value
                previewLoading = nil
                simulate(pack: url)
            } catch {
                previewLoading = nil
                alert = error.localizedDescription
            }
        }
    }

    /// Copies packs picked in Files into the library.
    func addToLibrary(_ urls: [URL]) {
        guard let lib = library else { return }
        let catalog = catalog
        runLocal(urls.count == 1 ? "Ajout à la bibliothèque" : "Ajout de \(urls.count) packs") { reporter in
            var added: [String] = [], errors: [String] = []
            for (i, url) in urls.enumerated() {
                try Task.checkCancellation()
                await reporter.step(i, of: urls.count, "Ajout de « \(StoryPack.title(fromFileName: url)) »")
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    if let item = try lib.add(url, catalog: catalog) {
                        added.append(item.identity?.title ?? StoryPack.title(fromFileName: url))
                    } else {
                        errors.append("« \(StoryPack.title(fromFileName: url)) » est déjà dans la bibliothèque.")
                    }
                } catch {
                    errors.append("\(url.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            _ = lib.scan(catalog: catalog)
            await MainActor.run { [errors, added] in
                if !errors.isEmpty { self.alert = errors.joined(separator: "\n\n") }
                else if !added.isEmpty { self.notice = added.count == 1 ? "« \(added[0]) » est dans la bibliothèque." : "\(added.count) packs ajoutés à la bibliothèque." }
            }
        }
    }

    /// Deletes packs from the library folder (for everyone sharing it).
    func deleteFromLibrary(_ items: [LibraryPack]) {
        guard let lib = library else { return }
        let catalog = catalog
        runLocal("Suppression") { _ in
            var errors: [String] = []
            for item in items {
                do { try lib.remove(item) } catch { errors.append("\(item.path) : \(error.localizedDescription)") }
            }
            _ = lib.scan(catalog: catalog)
            if !errors.isEmpty { await MainActor.run { self.alert = errors.joined(separator: "\n\n") } }
        }
    }

    /// Like `run`, for work that doesn't need the Lunii.
    func runLocal(_ title: String, _ work: @escaping @Sendable (JobReporter) async throws -> Void) {
        guard job == nil else { return }
        job = PhoneJob(title: title)
        let reporter = JobReporter(model: self)
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask(withName: title)
        let worker = Task.detached { try await work(reporter) }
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
            reloadLibraryItems()
        }
    }
}
