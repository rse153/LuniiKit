import Foundation

/// A named set of stories to show on the device (the others are hidden), in a given order.
/// E.g. "Le soir", "Vacances", "Léa".
public struct StoryCollection: Codable, Identifiable, Sendable, Hashable {
    public var id = UUID()
    public var name: String
    public var symbol: String = "star"
    /// Stories visible when the collection is applied, in play order.
    public var stories: [UUID]

    public init(name: String, symbol: String = "star", stories: [UUID]) {
        self.name = name
        self.symbol = symbol
        self.stories = stories
    }
}

/// Collections are stored per device (serial number) on the Mac.
public struct CollectionStore: Sendable {
    public var paths: AppPaths
    public init(paths: AppPaths = .standard) { self.paths = paths }

    private func file(_ serial: String) -> URL { paths.root.appendingPathComponent("collections/\(serial).json") }

    public func load(serial: String) -> [StoryCollection] {
        guard let d = try? Data(contentsOf: file(serial)) else { return [] }
        return (try? JSONDecoder().decode([StoryCollection].self, from: d)) ?? []
    }

    public func save(_ list: [StoryCollection], serial: String) throws {
        let url = file(serial)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(list).write(to: url, options: .atomic)
    }
}

extension Storyteller {
    /// Collection matching what is currently visible.
    public func currentCollection(named name: String, symbol: String = "star") -> StoryCollection {
        StoryCollection(name: name, symbol: symbol, stories: stories.filter { !$0.hidden }.map(\.uuid))
    }

    /// Shows exactly the stories of `collection` (in its order) and hides the others.
    /// Returns the stories of the collection that are no longer on the device.
    @discardableResult
    public func apply(_ collection: StoryCollection) throws -> [UUID] {
        let present = Set(stories.map(\.uuid))
        let wanted = collection.stories.filter(present.contains)
        let wantedSet = Set(wanted)
        try setHidden(stories.filter { !wantedSet.contains($0.uuid) }.map(\.uuid), hidden: true)
        try setHidden(wanted, hidden: false)
        try reorder(wanted + stories.map(\.uuid).filter { !wantedSet.contains($0) })
        return collection.stories.filter { !present.contains($0) }
    }

    /// The collection currently applied, if the visible stories match one exactly.
    public func activeCollection(in list: [StoryCollection]) -> StoryCollection? {
        let visible = stories.filter { !$0.hidden }.map(\.uuid)
        let present = Set(stories.map(\.uuid))
        return list.first { $0.stories.filter(present.contains) == visible }
    }
}
