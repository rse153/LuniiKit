import AppKit
import LuniiKit
import SwiftUI

@main
struct LuniiApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup("Lunii", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 540)
        }
        Settings {
            SettingsView().environment(model)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Installer des histoires…") { Panels.chooseInstall(model) }
                    .keyboardShortcut("i")
                    .disabled(model.device == nil || model.isBusy)
                Button("Ouvrir un dossier Lunii/Flam…") { Panels.chooseFolder(model) }
                    .keyboardShortcut("o")
                Button("Écouter un pack…") { Panels.chooseSimulate(model) }
                    .keyboardShortcut("t")
            }
            CommandMenu("Histoires") {
                Button("Monter tout en haut") { model.move(.top) }.keyboardShortcut(.upArrow, modifiers: .command)
                Button("Monter") { model.move(.up) }.keyboardShortcut(.upArrow, modifiers: .option)
                Button("Descendre") { model.move(.down) }.keyboardShortcut(.downArrow, modifiers: .option)
                Button("Descendre tout en bas") { model.move(.bottom) }.keyboardShortcut(.downArrow, modifiers: .command)
                Divider()
                Button("Cacher / afficher") {
                    let hide = model.stories.contains { model.selection.contains($0.uuid) && !$0.hidden }
                    model.setHidden(model.selection, hide)
                }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Mode nuit oui / non") {
                    let on = model.stories.contains { model.selection.contains($0.uuid) && !$0.nightMode }
                    model.setNightMode(model.selection, on)
                }.keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.device?.supportsNightMode != true)
                Divider()
                Button("Exporter…") { Panels.chooseExport(model, model.selection) }.keyboardShortcut("s")
                Button("Tout exporter…") { Panels.chooseExport(model, Set(model.stories.map(\.uuid))) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Supprimer") { model.remove(model.selection) }.keyboardShortcut(.delete)
            }
            CommandMenu("Appareil") {
                Button("Réglages du mode nuit…") { model.showNightMode = true }.disabled(model.device?.supportsNightMode != true)
                Button("Vérifier les histoires") { model.verify() }
                Button("Histoires perdues…") { model.showLost = true }
                Button("Importer les clés (Lunii v3)…") { Panels.chooseKeys(model) }
                Button("Sauvegarder la carte") { model.backup() }.keyboardShortcut("b")
                Button("Télécharger le firmware…") { model.showFirmware = true }.disabled(model.device == nil)
                Divider()
                Button("Mettre à jour le catalogue officiel") { Task { await model.refreshCatalog() } }
                Button("Importer la base STUdio (unofficial.json)…") { Panels.chooseStudioDB(model) }
                Divider()
                Button("Journal") { model.showLog = true }.keyboardShortcut("l")
                Button("Éjecter") { model.eject() }.keyboardShortcut("e")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched from `swift run`: become a regular app with a Dock icon and focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
enum Panels {
    static func chooseInstall(_ model: AppModel) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.prompt = "Installer"
        p.message = "Choisis des packs (.zip, .7z, .pk, .rar…) ou des dossiers qui en contiennent."
        if p.runModal() == .OK { model.install(p.urls) }
    }

    static func chooseFolder(_ model: AppModel) {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.prompt = "Ouvrir"
        if p.runModal() == .OK, let u = p.url { model.openFolder(u) }
    }

    static func chooseSimulate(_ model: AppModel) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.prompt = "Écouter"
        if p.runModal() == .OK, let u = p.url { model.simulate(pack: u) }
    }

    static func chooseExport(_ model: AppModel, _ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "Exporter ici"
        if p.runModal() == .OK, let u = p.url { model.export(ids, to: u) }
    }

    static func chooseKeys(_ model: AppModel) {
        let p = NSOpenPanel()
        p.prompt = "Importer"
        p.message = "Fichier de clés de la Lunii v3 (32 octets : clé puis IV)."
        if p.runModal() == .OK, let u = p.url { model.importKeys(u) }
    }

    static func chooseStudioDB(_ model: AppModel) {
        let p = NSOpenPanel()
        p.prompt = "Importer"
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".studio/db")
        if p.runModal() == .OK, let u = p.url {
            do {
                let n = try model.catalog.importStudioDatabase(u)
                model.success("\(n) titres importés depuis STUdio.")
                model.reloadStories()
            } catch {
                model.error("Base STUdio invalide : \(error.localizedDescription)")
            }
        }
    }
}
