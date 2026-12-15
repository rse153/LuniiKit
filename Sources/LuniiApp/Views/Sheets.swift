import LuniiKit
import SwiftUI

struct StoryInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let selected = model.stories.filter { model.selection.contains($0.uuid) }
        if selected.count == 1, let story = selected.first {
            let info = model.catalog.info(for: story.uuid)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Thumbnail(image: model.thumbnails[story.uuid])
                        .aspectRatio(4 / 3, contentMode: .fit)
                    Text(model.title(of: story.uuid)).font(.title3.bold())
                    if let a = info?.author { Text(a).foregroundStyle(.secondary) }
                    HStack {
                        Button { model.simulate(story) } label: { Label("Essayer", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                        Button { model.revealInFinder(story) } label: { Image(systemName: "folder") }.help("Afficher dans le Finder")
                    }
                    if let d = info?.description, !d.isEmpty { Text(d).font(.callout).textSelection(.enabled) }
                    Divider()
                    Toggle("Cachée", isOn: Binding(get: { story.hidden }, set: { model.setHidden([story.uuid], $0) }))
                    if model.device?.supportsNightMode == true {
                        Toggle("Mode nuit", isOn: Binding(get: { story.nightMode }, set: { model.setNightMode([story.uuid], $0) }))
                    }
                    Divider()
                    LabeledContent("Source", value: info?.official == true ? "Catalogue officiel" : "Non officielle")
                    if let s = model.sizes[story.uuid] {
                        LabeledContent("Taille", value: ByteCountFormatter.string(fromByteCount: s, countStyle: .file))
                    }
                    LabeledContent("Dossier", value: story.uuid.shortID).font(.callout.monospaced())
                    Text(story.uuid.uuidString).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                    HStack {
                        Button("Exporter…") { Panels.chooseExport(model, [story.uuid]) }
                        Spacer()
                        Button("Supprimer", role: .destructive) { model.remove([story.uuid]) }
                    }
                }
                .padding()
            }
        } else if selected.count > 1 {
            ContentUnavailableView("\(selected.count) histoires sélectionnées", systemImage: "square.stack")
        } else {
            ContentUnavailableView("Aucune sélection", systemImage: "book", description: Text("Choisis une histoire pour voir ses détails."))
        }
    }
}

struct NightModeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var config: LuniiConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Mode nuit", systemImage: config.nightModeEnabled ? "moon.stars.fill" : "sun.max.fill")
                .font(.title2.bold())
                .foregroundStyle(config.nightModeEnabled ? .indigo : .orange)
            Text("Le soir, la Lunii enchaîne quelques histoires marquées « mode nuit » puis s'éteint.")
                .foregroundStyle(.secondary)
            Toggle("Activer le mode nuit", isOn: $config.nightModeEnabled)
            Group {
                Toggle("Limiter le volume", isOn: $config.limitVolume)
                Toggle("Enchaîner les histoires", isOn: $config.autoplay)
                Stepper("Histoires à la suite : \(config.storyCount)", value: $config.storyCount, in: 1...8)
                    .disabled(!config.autoplay)
                Toggle("Revenir au mode jour après extinction", isOn: $config.backToDayMode)
            }
            .disabled(!config.nightModeEnabled)
            .padding(.leading, 20)
            HStack {
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Enregistrer") { model.saveConfig(config); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

struct LostStoriesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var lost: [Storyteller.LostStory] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Histoires perdues").font(.title2.bold())
            Text("Dossiers présents sur la carte mais absents de la liste de l'appareil (synchro interrompue, copie manuelle…).")
                .foregroundStyle(.secondary)
            if lost.isEmpty {
                ContentUnavailableView("Rien à signaler", systemImage: "checkmark.seal")
            } else {
                List(lost) { l in
                    HStack {
                        Image(systemName: l.problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(l.problems.isEmpty ? .green : .orange)
                        VStack(alignment: .leading) {
                            Text(model.title(of: l.uuid))
                            Text(l.problems.isEmpty ? l.uuid.shortID : l.problems.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: l.size, countStyle: .file)).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 200)
            }
            HStack {
                Button("Effacer", role: .destructive) {
                    if let dev = model.device {
                        do { model.success("\(ByteCountFormatter.string(fromByteCount: try dev.deleteLost(lost), countStyle: .file)) libérés.") } catch { model.error(error.localizedDescription) }
                    }
                    reload()
                }.disabled(lost.isEmpty)
                Spacer()
                Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Récupérer les valides") {
                    if let dev = model.device {
                        do { model.success("\(try dev.recover(lost)) histoire(s) récupérée(s).") } catch { model.error(error.localizedDescription) }
                    }
                    model.reloadStories()
                    reload()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!lost.contains { $0.problems.isEmpty })
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear(perform: reload)
    }

    private func reload() { lost = model.device?.lostStories(catalog: model.catalog) ?? [] }
}

struct VerifySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let report: [UUID: [String]]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Vérification").font(.title2.bold())
            if report.isEmpty {
                Label("Toutes les histoires sont complètes et lisibles.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else {
                List(report.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                    VStack(alignment: .leading) {
                        Text(model.title(of: id)).bold()
                        Text(report[id]!.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 200)
            }
            HStack {
                if report.values.contains(where: { $0.contains { $0.contains("bt") } }) {
                    Button("Réparer les autorisations") { model.repairAuthorizations() }
                }
                Spacer()
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

struct LogSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            Text("Journal").font(.title2.bold())
            List(model.log.reversed()) { e in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: icon(e.kind)).foregroundStyle(color(e.kind))
                    Text(e.date, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(e.text).textSelection(.enabled)
                }
            }
            .frame(minHeight: 300)
            HStack {
                Button("Effacer") { model.log.removeAll() }
                Spacer()
                Button("Fermer") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640)
    }

    private func icon(_ k: LogEntry.Kind) -> String {
        switch k {
        case .info: "info.circle"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func color(_ k: LogEntry.Kind) -> Color {
        switch k {
        case .info: .secondary
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }
}
