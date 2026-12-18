import ArgumentParser
import Foundation
import LuniiKit

@main
struct Lunii: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "lunii",
        abstract: "Gère les histoires d'une Lunii (v1, v2, v3) ou d'une Flam branchée sur ce Mac.",
        subcommands: [Devices.self, Info.self, List.self, Inspect.self, Install.self, Remove.self, Hide.self, Show.self,
                      NightMode.self, Move.self, Config.self, Export.self, Verify.self, Lost.self, Catalog.self,
                      Keys.self, Clean.self, Eject.self, Backup.self, Collection.self, Library.self, Report.self,
                      FirmwareCommand.self, Podcast.self]
    )
}

// MARK: Shared options

struct DeviceOption: ParsableArguments {
    @Option(name: .shortAndLong, help: "Chemin de la Lunii/Flam (par défaut : celle qui est branchée).")
    var device: String?

    func open() throws -> Storyteller {
        if let device { return try Storyteller(root: URL(fileURLWithPath: device)) }
        let found = Volumes.storytellers()
        switch found.count {
        case 0: throw ValidationError("Aucune Lunii ni Flam branchée. Branche-la ou précise --device <chemin>.")
        case 1: return try Storyteller(root: found[0])
        default: throw ValidationError("Plusieurs appareils branchés : précise --device (\(found.map(\.path).joined(separator: ", "))).")
        }
    }
}

let catalog = StoryCatalog()

func title(_ id: UUID) -> String { catalog.info(for: id)?.title ?? "Histoire inconnue" }

func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

func progressBar(_ prefix: String) -> ProgressHandler {
    { e in
        let width = 30
        let done = e.total > 0 ? width * e.completed / e.total : width
        let bar = String(repeating: "█", count: done) + String(repeating: "·", count: width - done)
        FileHandle.standardError.write(Data("\r\(prefix) \(bar) \(e.completed)/\(e.total)\u{1B}[K".utf8))
        if e.completed == e.total { FileHandle.standardError.write(Data("\n".utf8)) }
    }
}

func stories(_ dev: Storyteller, _ queries: [String]) throws -> [DeviceStory] {
    try queries.map { try dev.story(matching: $0) }
}

// MARK: Commands

struct Devices: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Liste les appareils branchés.")
    func run() throws {
        let scan = Volumes.scan()
        let usb = USBStorytellers.attached()
        if scan.storytellers.isEmpty, scan.denied.isEmpty, usb.isEmpty { print("Aucun appareil détecté."); return }
        for url in scan.storytellers {
            if let d = try? Storyteller(root: url) {
                print("\(d.modelName)  \(url.path)  n° \(d.serial)  fw \(d.firmware)  \(d.stories.count) histoires")
            } else {
                print("?  \(url.path)  (illisible)")
            }
        }
        // Plugged in but unusable: say what the system sees and what to try.
        if let why = DeviceDiagnosis.make(usb: usb, denied: scan.denied, mounted: scan.storytellers.count, sinceUSB: .infinity) {
            print("!  \(why.title)")
            for line in why.details { print("   - \(line)") }
        }
    }
}

struct Info: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Affiche les informations de l'appareil.")
    @OptionGroup var dev: DeviceOption
    func run() throws {
        let d = try dev.open()
        print("Modèle    : \(d.modelName)")
        print("Volume    : \(d.root.path)")
        print("N° série  : \(d.serial)")
        print("Firmware  : \(d.firmware)")
        print("Histoires : \(d.stories.count) (\(d.stories.filter(\.hidden).count) cachées)")
        print("Espace    : \(size(d.freeSpace)) libres sur \(size(d.totalSpace))")
        if let c = d.config {
            print("Mode nuit : \(c.nightModeEnabled ? "activé" : "désactivé"), \(c.storyCount) histoire(s), volume \(c.limitVolume ? "limité" : "normal")")
        }
        if let b = d.installBlocker { print("⚠️  \(b)") }
    }
}

struct List: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Liste les histoires, dans l'ordre de l'appareil.")
    @OptionGroup var dev: DeviceOption
    @Flag(help: "Affiche la taille de chaque histoire.") var sizes = false
    func run() throws {
        let d = try dev.open()
        for (i, s) in d.stories.enumerated() {
            let flags = (s.hidden ? "caché " : "") + (s.nightMode ? "🌙" : "")
            let src = catalog.isOfficial(s.uuid) ? "O" : "T"
            let sz = sizes ? "  \(size(d.size(of: s)))" : ""
            print(String(format: "%3d", i + 1) + "  \(s.uuid.uuidString)  \(src)  \(title(s.uuid))  \(flags)\(sz)")
        }
    }
}

struct Inspect: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Analyse un pack sans l'installer.")
    @Argument(help: "Fichier .zip, .7z, .pk… ou dossier.") var pack: String
    func run() throws {
        let p = try PackReader.open(URL(fileURLWithPath: pack))
        print("Format      : \(p.format.rawValue)")
        print("UUID        : \(p.uuid.uuidString)")
        print("Titre       : \(p.displayTitle(catalog: catalog))")
        print("Fichiers    : \(p.files.count), \(size(p.estimatedSize))")
        print("Mode nuit   : \(p.nightMode ? "oui" : "non")")
        if p.needsTranscoding {
            print("Audio       : conversion nécessaire \(AudioConverter.canTranscode ? "(ffmpeg trouvé)" : "⚠️ ffmpeg introuvable")")
        }
        if p.format.isDeviceBound { print("⚠️  Sauvegarde liée à un appareil précis.") }
    }
}

struct Install: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Installe un ou plusieurs packs (fichiers ou dossiers de packs).")
    @OptionGroup var dev: DeviceOption
    @Argument(help: "Packs .zip, .7z, .pk, .rar… ou dossiers les contenant.") var packs: [String]
    @Flag(help: "Harmonise le volume des sons (ffmpeg).") var normalize = false
    @Flag(help: "Copie aussi les packs dans la bibliothèque.") var addToLibrary = false

    func run() async throws {
        let d = try dev.open()
        var files: [URL] = []
        for p in packs {
            let url = URL(fileURLWithPath: p)
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue, (try? PackReader.open(url)) == nil {
                let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
                while let f = e?.nextObject() as? URL {
                    if Archive.supportedExtensions.contains(f.pathExtension.lowercased()) { files.append(f) }
                }
                files.sort { $0.path < $1.path }
            } else {
                files.append(url)
            }
        }
        var ok = 0
        for (i, f) in files.enumerated() {
            print("[\(i + 1)/\(files.count)] \(f.lastPathComponent)")
            do {
                let pack = try PackReader.open(f)
                let name = pack.title ?? catalog.info(for: pack.uuid)?.title ?? pack.uuid.uuidString
                print("  \(pack.format.rawValue) — \(name)")
                try d.install(pack, catalog: catalog, options: InstallOptions(normalizeVolume: normalize), progress: progressBar("  "))
                if addToLibrary { try PackLibrary().add(f, catalog: catalog) }
                print("  ✅ installée")
                ok += 1
            } catch {
                print("  ❌ \(error.localizedDescription)")
            }
        }
        Volumes.clean(d.root)
        print("\(ok)/\(files.count) installée(s). Pense à éjecter l'appareil (lunii eject) avant de le débrancher.")
        if ok < files.count { throw ExitCode(1) }
    }
}

struct Remove: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Supprime des histoires (UUID ou fin d'UUID).")
    @OptionGroup var dev: DeviceOption
    @Argument var ids: [String]
    @Flag(name: .shortAndLong, help: "Ne pas demander de confirmation.") var yes = false
    func run() throws {
        let d = try dev.open()
        let list = try stories(d, ids)
        if !yes {
            print("Supprimer : \(list.map { title($0.uuid) }.joined(separator: ", ")) ? [o/N] ", terminator: "")
            guard let r = readLine(), ["o", "oui", "y", "yes"].contains(r.lowercased()) else { print("Annulé."); return }
        }
        try d.remove(list.map(\.uuid))
        print("Supprimée(s).")
    }
}

struct Hide: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Cache des histoires (gardées sur la carte, invisibles et protégées de la synchro Luniistore).")
    @OptionGroup var dev: DeviceOption
    @Argument var ids: [String]
    func run() throws { let d = try dev.open(); try d.setHidden(try stories(d, ids).map(\.uuid), hidden: true) }
}

struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Réaffiche des histoires cachées.")
    @OptionGroup var dev: DeviceOption
    @Argument var ids: [String]
    func run() throws { let d = try dev.open(); try d.setHidden(try stories(d, ids).map(\.uuid), hidden: false) }
}

struct NightMode: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "nightmode", abstract: "Active/désactive le mode nuit pour des histoires.")
    @OptionGroup var dev: DeviceOption
    @Argument(help: "on ou off") var state: String
    @Argument var ids: [String]
    func run() throws {
        let d = try dev.open()
        try d.setNightMode(try stories(d, ids).map(\.uuid), enabled: state == "on")
    }
}

struct Move: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Change l'ordre des histoires.")
    @OptionGroup var dev: DeviceOption
    @Argument(help: "up, down, top ou bottom") var direction: String
    @Argument var ids: [String]
    func run() throws {
        let d = try dev.open()
        let m: Storyteller.Move
        switch direction {
        case "up": m = .up
        case "down": m = .down
        case "top": m = .top
        case "bottom": m = .bottom
        default: throw ValidationError("Direction inconnue : \(direction)")
        }
        try d.move(Set(try stories(d, ids).map(\.uuid)), m)
    }
}

struct Config: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Réglages du mode nuit de la Lunii.")
    @OptionGroup var dev: DeviceOption
    @Option(help: "on/off") var nightMode: String?
    @Option(help: "on/off : limite le volume en mode nuit") var limitVolume: String?
    @Option(help: "Nombre d'histoires enchaînées (1-8)") var stories: Int?
    @Option(help: "on/off : enchaîner les histoires") var autoplay: String?
    @Option(help: "on/off : revenir au mode jour après extinction") var backToDay: String?
    func run() throws {
        let d = try dev.open()
        guard var c = d.config else { throw ValidationError("Pas de réglages sur cet appareil.") }
        if let v = nightMode { c.nightModeEnabled = v == "on" }
        if let v = limitVolume { c.limitVolume = v == "on" }
        if let v = stories { c.storyCount = v }
        if let v = autoplay { c.autoplay = v == "on" }
        if let v = backToDay { c.backToDayMode = v == "on" }
        if c != d.config { try d.saveConfig(c) }
        print("Mode nuit \(c.nightModeEnabled ? "activé" : "désactivé") · volume \(c.limitVolume ? "limité" : "normal") · \(c.storyCount) histoire(s) · enchaînement \(c.autoplay ? "oui" : "non") · retour jour \(c.backToDayMode ? "oui" : "non")")
    }
}

struct Export: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Exporte des histoires (non officielles) dans un dossier.")
    @OptionGroup var dev: DeviceOption
    @Option(name: .shortAndLong, help: "Dossier de destination") var to: String = "."
    @Flag(help: "Toutes les histoires") var all = false
    @Argument var ids: [String] = []
    func run() async throws {
        let d = try dev.open()
        if !catalog.hasOfficialCatalog { try await catalog.refreshOfficial() }
        let list = all ? d.stories : try stories(d, ids)
        for s in list {
            do {
                let out = try d.export(s, to: URL(fileURLWithPath: to), catalog: catalog, progress: progressBar("  "))
                print("✅ \(title(s.uuid)) → \(out.lastPathComponent)")
            } catch {
                print("⏭  \(title(s.uuid)) : \(error.localizedDescription)")
            }
        }
    }
}

struct Verify: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Vérifie l'intégrité de chaque histoire installée.")
    @OptionGroup var dev: DeviceOption
    @Flag(help: "Répare les fichiers d'autorisation (bt) invalides (Lunii v1/v2).") var repair = false
    func run() throws {
        let d = try dev.open()
        let report = d.verifyAll()
        if report.isEmpty { print("✅ \(d.stories.count) histoire(s), aucun problème."); return }
        for (id, issues) in report {
            print("❌ \(title(id)) (\(id.shortID)) : \(issues.joined(separator: ", "))")
            if repair, issues.contains(where: { $0.contains("bt") }), let s = d.stories.first(where: { $0.uuid == id }) {
                try d.repairAuthorization(s)
                print("   🔧 bt réécrit")
            }
        }
    }
}

struct Lost: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Histoires présentes sur la carte mais absentes de la liste.")
    @OptionGroup var dev: DeviceOption
    @Flag(help: "Les remettre dans la liste") var recover = false
    @Flag(help: "Les effacer pour libérer de la place") var delete = false
    func run() throws {
        let d = try dev.open()
        let lost = d.lostStories(catalog: catalog)
        if lost.isEmpty { print("Aucune histoire perdue."); return }
        for l in lost {
            print("\(l.problems.isEmpty ? "✅" : "⚠️ ") \(l.uuid.shortID)  \(title(l.uuid))  \(size(l.size))  \(l.problems.joined(separator: ", "))")
        }
        if recover { print("\(try d.recover(lost)) histoire(s) récupérée(s).") }
        if delete { print("\(size(try d.deleteLost(lost))) libérés.") }
    }
}

struct Catalog: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Catalogue des titres d'histoires.",
                                                    subcommands: [Refresh.self, Search.self, ImportStudio.self])
    struct Refresh: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Télécharge le catalogue officiel Lunii.")
        func run() async throws {
            try await catalog.refreshOfficial()
            print("\(catalog.officialCount) histoires officielles, \(catalog.thirdPartyCount) non officielles.")
        }
    }
    struct Search: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Cherche une histoire par titre ou UUID.")
        @Argument var text: String
        func run() { for (id, i) in catalog.search(text).prefix(50) { print("\(id.uuidString)  \(i.official ? "O" : "T")  \(i.title)") } }
    }
    struct ImportStudio: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "import-studio", abstract: "Importe la base unofficial.json de STUdio.")
        @Argument var file: String
        func run() throws { print("\(try catalog.importStudioDatabase(URL(fileURLWithPath: file))) entrées importées.") }
    }
}

struct Keys: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Importe le fichier de clés d'une Lunii v3 (32 octets).")
    @OptionGroup var dev: DeviceOption
    @Argument var file: String
    func run() throws {
        let d = try dev.open()
        try KeyStore().importDeviceKeys(from: URL(fileURLWithPath: file), serial: d.serial)
        print("Clés enregistrées pour \(d.serial).")
    }
}

struct Clean: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Retire les fichiers parasites de macOS (._*, .DS_Store) et désactive Spotlight sur l'appareil.")
    @OptionGroup var dev: DeviceOption
    func run() throws { print("\(Volumes.clean(try dev.open().root)) fichier(s) retiré(s).") }
}

struct Eject: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Nettoie puis éjecte l'appareil.")
    @OptionGroup var dev: DeviceOption
    func run() async throws {
        let d = try dev.open()
        try await Volumes.eject(d.root)
        print("Éjecté : tu peux débrancher.")
    }
}

// MARK: Backups

struct Backup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Sauvegardes complètes de la carte sur le Mac.",
                                                    subcommands: [Create.self, ListBackups.self, Restore.self, Transfer.self])
    struct Create: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Sauvegarde toute la carte (incrémental).")
        @OptionGroup var dev: DeviceOption
        @Option(help: "Nombre de sauvegardes gardées") var keep = 5
        func run() throws {
            let b = try CardBackups.create(try dev.open(), keep: keep, progress: progressBar("  "))
            print("✅ \(b.url.path)")
        }
    }
    struct ListBackups: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "Liste les sauvegardes.")
        func run() {
            for b in CardBackups.list() {
                print("\(b.date.formatted(date: .abbreviated, time: .shortened))  \(b.model) n° \(b.serial)  \(b.storyCount) histoires  \(b.url.lastPathComponent)")
            }
        }
    }
    static func find(_ name: String) throws -> CardBackup {
        guard let b = CardBackups.list().first(where: { $0.url.lastPathComponent == name || $0.url.path == name }) else {
            throw ValidationError("Sauvegarde introuvable : \(name) (voir lunii backup list)")
        }
        return b
    }
    struct Restore: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remet la carte dans l'état d'une sauvegarde (même appareil).")
        @OptionGroup var dev: DeviceOption
        @Argument(help: "Nom de la sauvegarde (date)") var name: String
        func run() throws {
            try CardBackups.restore(try Backup.find(name), to: try dev.open(), progress: progressBar("  "))
            print("✅ Restaurée.")
        }
    }
    struct Transfer: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Réinstalle les histoires d'une sauvegarde sur un autre appareil.")
        @OptionGroup var dev: DeviceOption
        @Argument var name: String
        func run() throws {
            let r = try CardBackups.transfer(try Backup.find(name), to: try dev.open(), catalog: catalog, progress: progressBar("  "))
            print("✅ \(r.installed.count) installée(s), \(r.alreadyThere.count) déjà présente(s), \(r.skippedOfficial.count) officielle(s) à retélécharger depuis Luniistore.")
            for (id, e) in r.failed { print("❌ \(title(id)) : \(e)") }
        }
    }
}

// MARK: Collections

struct Collection: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Collections d'histoires (ex. « Le soir ») : n'affiche que celles-ci sur l'appareil.",
                                                    subcommands: [ListC.self, Save.self, Apply.self, Delete.self])
    struct ListC: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list")
        @OptionGroup var dev: DeviceOption
        func run() throws {
            let d = try dev.open()
            let list = CollectionStore().load(serial: d.serial)
            let active = d.activeCollection(in: list)?.id
            for c in list { print("\(c.id == active ? "▶︎" : " ") \(c.name) (\(c.stories.count) histoires)") }
        }
    }
    struct Save: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Enregistre les histoires visibles comme collection.")
        @OptionGroup var dev: DeviceOption
        @Argument var name: String
        func run() throws {
            let d = try dev.open()
            let store = CollectionStore()
            var list = store.load(serial: d.serial).filter { $0.name != name }
            list.append(d.currentCollection(named: name))
            try store.save(list, serial: d.serial)
            print("✅ « \(name) » enregistrée.")
        }
    }
    struct Apply: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Affiche la collection, cache le reste.")
        @OptionGroup var dev: DeviceOption
        @Argument var name: String
        func run() throws {
            let d = try dev.open()
            guard let c = CollectionStore().load(serial: d.serial).first(where: { $0.name == name }) else { throw ValidationError("Collection inconnue") }
            let missing = try d.apply(c)
            print("✅ « \(name) » appliquée\(missing.isEmpty ? "" : " (\(missing.count) histoire(s) absente(s) de l'appareil)").")
        }
    }
    struct Delete: ParsableCommand {
        @OptionGroup var dev: DeviceOption
        @Argument var name: String
        func run() throws {
            let d = try dev.open()
            let store = CollectionStore()
            try store.save(store.load(serial: d.serial).filter { $0.name != name }, serial: d.serial)
        }
    }
}

// MARK: Library

struct Library: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Bibliothèque de packs sur le Mac (~/Documents/Lunii).",
                                                    subcommands: [Scan.self, Add.self])
    struct Scan: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Liste les packs et indique s'ils sont sur l'appareil.")
        @Option var folder: String?
        @OptionGroup var dev: DeviceOption
        func run() throws {
            let lib = PackLibrary(folder: folder.map { URL(fileURLWithPath: $0) } ?? PackLibrary.defaultFolder)
            let onDevice = Set(((try? dev.open())?.stories ?? []).map(\.uuid))
            for i in lib.scan(catalog: catalog) {
                let mark = i.identity.map { onDevice.contains($0.uuid) ? "✅" : "  " } ?? "⚠️"
                print("\(mark) \(i.identity?.title ?? i.error ?? "?")  —  \(i.path)")
            }
        }
    }
    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Copie des packs dans la bibliothèque.")
        @Option var folder: String?
        @Argument var packs: [String]
        func run() throws {
            let lib = PackLibrary(folder: folder.map { URL(fileURLWithPath: $0) } ?? PackLibrary.defaultFolder)
            for p in packs {
                let added = try lib.add(URL(fileURLWithPath: p), catalog: catalog)
                print(added == nil ? "⏭  déjà présent : \(p)" : "✅ \(added!.path)")
            }
        }
    }
}

struct Report: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Occupation de la carte, doublons, histoires non sauvegardées.")
    @OptionGroup var dev: DeviceOption
    func run() throws {
        let d = try dev.open()
        let r = CardReport(device: d, catalog: catalog, library: PackLibrary(), backup: CardBackups.list(serial: d.serial).first)
        print("Histoires : \(size(r.storiesSize)) · autres fichiers : \(size(r.otherSize)) · libre : \(size(r.free)) / \(size(r.total))")
        print("\nLes plus grosses :")
        for e in r.entries.prefix(10) { print("  \(size(e.size).padding(toLength: 10, withPad: " ", startingAt: 0)) \(e.title)\(e.story.hidden ? " (cachée)" : "")") }
        if !r.duplicates.isEmpty {
            print("\nDoublons :")
            for g in r.duplicates { print("  \(g[0].title) ×\(g.count)") }
        }
        if !r.unprotected.isEmpty {
            print("\nNi dans la bibliothèque ni sauvegardées :")
            for e in r.unprotected { print("  \(e.title)") }
        }
    }
}

struct FirmwareCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "firmware", abstract: "Télécharge le dernier firmware de l'appareil (compte Luniistore).")
    @OptionGroup var dev: DeviceOption
    @Option(help: "E-mail du compte Luniistore") var email: String
    @Option(name: .shortAndLong, help: "Dossier de destination") var to: String = "."
    func run() async throws {
        let d = try dev.open()
        guard let pw = getpass("Mot de passe Luniistore : ").map({ String(cString: $0) }), !pw.isEmpty else { throw ExitCode(1) }
        let session = try await Firmware.login(email: email, password: pw)
        for f in try await Firmware.download(for: d, auth: session, to: URL(fileURLWithPath: to)) { print("✅ \(f.path)") }
    }
}

struct Podcast: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Lit un podcast (flux RSS, Apple Podcasts, page radiofrance.fr), ou vérifie tout le catalogue jeunesse de Radio France.")

    @Argument(help: "Lien du podcast.")
    var link: String?

    @Flag(help: "Charge chaque podcast du catalogue Radio France jeunesse et dit lesquels ne marchent pas.")
    var checkRadioFrance = false

    func run() async throws {
        if checkRadioFrance {
            let shows = try await PodcastDirectory.radioFranceKids()
            print("\(shows.count) podcasts")
            var failed = 0
            try await withThrowingTaskGroup(of: String.self) { group in
                var pending = shows[...]
                func next() {
                    guard let show = pending.popFirst() else { return }
                    group.addTask {
                        do {
                            let (feed, keep) = try await PodcastFeed.load(show.link)
                            let first = feed.items.first.map { feed.menuTitle($0) } ?? "-"
                            return "OK    \(feed.items.count)\t\(feed.isSerial ? "série" : "     ")\t\(show.group ?? "")\t\(show.title) → « \(first) »\t\(keep == show.link ? "page" : "flux")"
                        } catch {
                            return "ÉCHEC \(show.group ?? "")\t\(show.title)\t\(show.link.absoluteString)\t\(error.localizedDescription)"
                        }
                    }
                }
                for _ in 0..<2 { next() }
                while let line = try await group.next() {
                    if line.hasPrefix("ÉCHEC") { failed += 1 }
                    print(line)
                    next()
                }
            }
            print("\(failed) échec(s) sur \(shows.count)")
            return
        }
        guard let link, let url = URL(string: link) else { throw ValidationError("Donne un lien.") }
        let (feed, keep) = try await PodcastFeed.load(url)
        print("\(feed.title) — \(feed.items.count) épisodes\(feed.isSerial ? " (série)" : "") — \(keep.absoluteString)")
        for item in feed.items {
            print("  \(feed.menuTitle(item))  [\(item.duration.map { "\(Int($0 / 60)) min" } ?? "?")]  \(item.audioURL.lastPathComponent)")
        }
    }
}
