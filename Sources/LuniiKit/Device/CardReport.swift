import Foundation

/// Where the space goes on a card, duplicates, and stories that exist nowhere else.
public struct CardReport: Sendable {
    public struct Entry: Sendable, Identifiable {
        public var story: DeviceStory
        public var title: String
        public var size: Int64
        public var inLibrary: Bool
        public var inBackup: Bool
        public var id: UUID { story.uuid }
    }

    public var entries: [Entry]
    public var free: Int64
    public var total: Int64
    /// Groups of stories sharing the same title (different UUIDs: versions or copies).
    public var duplicates: [[Entry]]

    public var storiesSize: Int64 { entries.reduce(0) { $0 + $1.size } }
    public var otherSize: Int64 { max(0, total - free - storiesSize) }
    public var hiddenSize: Int64 { entries.filter(\.story.hidden).reduce(0) { $0 + $1.size } }
    /// Stories neither in the library nor in the latest backup.
    public var unprotected: [Entry] { entries.filter { !$0.inLibrary && !$0.inBackup } }

    public init(device: Storyteller, catalog: StoryCatalog, library: PackLibrary?, backup: CardBackup?) {
        let backedUp = Set((try? backup?.open())?.stories.map(\.uuid) ?? [])
        let lib = library?.uuids ?? []
        entries = device.stories.map { s in
            Entry(story: s, title: catalog.info(for: s.uuid)?.title ?? s.uuid.shortID, size: device.size(of: s),
                  inLibrary: lib.contains(s.uuid), inBackup: backedUp.contains(s.uuid))
        }.sorted { $0.size > $1.size }
        free = device.freeSpace
        total = device.totalSpace
        let groups = Dictionary(grouping: entries) {
            $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
        }
        duplicates = groups.values.filter { $0.count > 1 }.sorted { $0[0].title < $1[0].title }
    }
}
