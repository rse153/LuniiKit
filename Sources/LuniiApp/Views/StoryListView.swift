import LuniiKit
import SwiftUI

struct StoryListView: View {
    @Environment(AppModel.self) private var model
    let device: Storyteller

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if let blocker = device.installBlocker {
                Banner(text: blocker, action: "Importer les clés…") { Panels.chooseKeys(model) }
            }
            if model.stories.isEmpty {
                ContentUnavailableView {
                    Label("Aucune histoire", systemImage: "books.vertical")
                } description: {
                    Text("Glisse des packs (.zip, .7z, .pk…) ici pour les installer.")
                } actions: {
                    Button("Installer des histoires…") { Panels.chooseInstall(model) }
                }
                .frame(maxHeight: .infinity)
            } else {
                List(selection: $model.selection) {
                    ForEach(model.visibleStories) { story in
                        StoryRow(story: story).tag(story.uuid)
                    }
                    .onMove(perform: model.filter.isEmpty && !model.isBusy ? { model.reorder(from: $0, to: $1) } : nil)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    StoryMenu(ids: ids)
                } primaryAction: { ids in
                    if let id = ids.first, let s = model.stories.first(where: { $0.uuid == id }) { model.simulate(s) }
                }
                .onDeleteCommand { model.remove(model.selection) }
                .disabled(model.isBusy)
            }
            StatusBar(device: device)
        }
    }
}

struct StoryRow: View {
    @Environment(AppModel.self) private var model
    let story: DeviceStory

    var body: some View {
        let info = model.catalog.info(for: story.uuid)
        HStack(spacing: 12) {
            Thumbnail(image: model.thumbnails[story.uuid])
                .frame(width: 64, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: story.uuid)).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(info?.official == true ? "Officielle" : (info == nil ? "Inconnue" : "Perso"))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background((info?.official == true ? Color.blue : Color.purple).opacity(0.15), in: Capsule())
                    Text(story.uuid.uuidString).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if model.libraryUUIDs.contains(story.uuid) {
                Image(systemName: "books.vertical.fill").foregroundStyle(.teal).help("Aussi dans la bibliothèque : peut être retirée puis réinstallée")
            }
            if story.nightMode { Image(systemName: "moon.zzz.fill").foregroundStyle(.indigo).help("Disponible en mode nuit") }
            if story.hidden { Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Cachée (protégée de la synchro Luniistore)") }
            if let size = model.sizes[story.uuid] {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .trailing)
            }
        }
        .opacity(story.hidden ? 0.5 : 1)
        .padding(.vertical, 2)
    }
}

struct Thumbnail: View {
    let image: NSImage?
    var body: some View {
        // The image is an overlay so that it fills the frame without ever changing its size.
        RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "book.closed").foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct StoryMenu: View {
    @Environment(AppModel.self) private var model
    let ids: Set<UUID>

    var body: some View {
        let list = model.stories.filter { ids.contains($0.uuid) }
        if list.count == 1, let s = list.first {
            Button("Écouter l'histoire") { model.simulate(s) }
            Button("Afficher dans le Finder") { model.revealInFinder(s) }
            Divider()
        }
        let anyVisible = list.contains { !$0.hidden }
        Button(anyVisible ? "Cacher" : "Afficher") { model.setHidden(ids, anyVisible) }
        if model.device?.supportsNightMode == true {
            let anyOff = list.contains { !$0.nightMode }
            Button(anyOff ? "Activer le mode nuit" : "Désactiver le mode nuit") { model.setNightMode(ids, anyOff) }
        }
        Menu("Déplacer") {
            Button("Tout en haut") { model.selection = ids; model.move(.top) }
            Button("Monter") { model.selection = ids; model.move(.up) }
            Button("Descendre") { model.selection = ids; model.move(.down) }
            Button("Tout en bas") { model.selection = ids; model.move(.bottom) }
        }
        Divider()
        Button("Exporter…") { Panels.chooseExport(model, ids) }
        Divider()
        Button("Supprimer", role: .destructive) { model.remove(ids) }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model
    let device: Storyteller

    var body: some View {
        HStack(spacing: 16) {
            Label("N° \(device.serial)", systemImage: "number")
                .lineLimit(1).fixedSize()
                .help("Cliquer pour copier")
                .onTapGesture {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(device.serial, forType: .string)
                }
            Label("fw \(device.firmware)", systemImage: "cpu").lineLimit(1).fixedSize()
            Spacer()
            Text("\(model.visibleStories.count) histoires")
            Text("\(ByteCountFormatter.string(fromByteCount: device.freeSpace, countStyle: .file)) libres")
                .foregroundStyle(device.freeSpace < 500_000_000 ? .orange : .secondary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.bar)
    }
}

struct Banner: View {
    let text: String
    let action: String
    let perform: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "key.fill").foregroundStyle(.orange)
            Text(text).font(.callout)
            Spacer()
            Button(action, action: perform)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
    }
}
