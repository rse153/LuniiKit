import Foundation
import LuniiKit

/// Filters and sort order of the library view.
struct LibraryFilter: Equatable {
    enum Duration: String, CaseIterable, Identifiable {
        case short = "Moins de 30 min", medium = "30 min à 1 h", long = "Plus d'1 h"
        var id: String { rawValue }
        func contains(_ t: TimeInterval) -> Bool {
            switch self {
            case .short: t < 30 * 60
            case .medium: t >= 30 * 60 && t <= 60 * 60
            case .long: t > 60 * 60
            }
        }
    }
    enum Origin: String, CaseIterable, Identifiable {
        case official = "Officielles Lunii", community = "Communauté"
        var id: String { rawValue }
    }
    enum Presence: String, CaseIterable, Identifiable {
        case missing = "Pas encore sur la Lunii", present = "Déjà sur la Lunii"
        var id: String { rawValue }
    }
    enum Sort: String, CaseIterable, Identifiable {
        case title = "Titre", age = "Âge", duration = "Durée", size = "Taille", added = "Date d'ajout"
        var id: String { rawValue }
    }

    var ages: Set<Int> = []
    var durations: Set<Duration> = []
    var origin: Origin?
    var presence: Presence?
    var nightModeOnly = false
    var favoritesOnly = false
    var duplicatesOnly = false
    var sort: Sort = .title
    var ascending = true

    var isActive: Bool {
        !ages.isEmpty || !durations.isEmpty || origin != nil || presence != nil || nightModeOnly || favoritesOnly || duplicatesOnly
    }

    mutating func reset() {
        let (s, a) = (sort, ascending)
        self = LibraryFilter()
        sort = s
        ascending = a
    }
}

/// What the library knows about one pack, for filtering, sorting and display.
struct LibraryEntry: Identifiable {
    let item: LibraryPack
    let title: String
    let info: StoryInfo?
    let age: Int?
    let onDevice: Bool
    let favorite: Bool
    /// Why this pack looks like a duplicate of another library pack (nil: it doesn't).
    var duplicate: String?
    var id: String { item.id }
    var uuid: UUID? { item.identity?.uuid }
    var duration: TimeInterval? { info?.duration }
    var official: Bool { info?.official == true }
    var nightMode: Bool { item.identity?.nightMode ?? info?.nightMode ?? false }

    /// Age from the catalog, else from a "(5+)" in the file name.
    static func age(of item: LibraryPack, info: StoryInfo?) -> Int? {
        if let a = info?.ageMin { return a }
        guard let r = item.path.range(of: #"\((\d+)\+\)"#, options: .regularExpression) else { return nil }
        return Int(item.path[r].dropFirst().dropLast(2))
    }

    func matches(_ f: LibraryFilter, text: String) -> Bool {
        if !f.ages.isEmpty, !(age.map(f.ages.contains) ?? false) { return false }
        if !f.durations.isEmpty, !(duration.map { d in f.durations.contains { $0.contains(d) } } ?? false) { return false }
        if let o = f.origin, (o == .official) != official { return false }
        if let p = f.presence, (p == .present) != onDevice { return false }
        if f.nightModeOnly && !nightMode { return false }
        if f.favoritesOnly && !favorite { return false }
        if f.duplicatesOnly && duplicate == nil { return false }
        let q = text.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            let haystack = title + " " + (info?.searchableText ?? "") + " " + item.path
            // Every word must match (accents and case ignored).
            for word in q.split(separator: " ") where !haystack.localizedStandardContains(word) { return false }
        }
        return true
    }

    /// Marks packs holding the same story (same id) or with the same title.
    static func markDuplicates(_ list: inout [LibraryEntry]) {
        let byID = Dictionary(grouping: list.indices.filter { list[$0].uuid != nil }) { list[$0].uuid! }
        let byTitle = Dictionary(grouping: list.indices) { StoryCatalog.normalizedTitle(list[$0].title) }
        for i in list.indices {
            if let id = list[i].uuid, let same = byID[id], same.count > 1 {
                let others = same.filter { $0 != i }.map { list[$0].item.path }
                list[i].duplicate = "Même histoire que : " + others.joined(separator: ", ")
            } else if let same = byTitle[StoryCatalog.normalizedTitle(list[i].title)], same.count > 1, !list[i].title.isEmpty {
                let others = same.filter { $0 != i }.map { list[$0].item.path }
                list[i].duplicate = "Même titre que : " + others.joined(separator: ", ") + " (peut-être une autre version)"
            }
        }
    }

    static func sorted(_ list: [LibraryEntry], by sort: LibraryFilter.Sort, ascending: Bool) -> [LibraryEntry] {
        func byTitle(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool { a.title.localizedStandardCompare(b.title) == .orderedAscending }
        let s = list.sorted { a, b in
            switch sort {
            case .title: return byTitle(a, b)
            case .age: return (a.age ?? 99, a.title) < (b.age ?? 99, b.title)
            case .duration: return (a.duration ?? .infinity) == (b.duration ?? .infinity) ? byTitle(a, b) : (a.duration ?? .infinity) < (b.duration ?? .infinity)
            case .size: return a.item.size == b.item.size ? byTitle(a, b) : a.item.size < b.item.size
            case .added: return a.item.modified == b.item.modified ? byTitle(a, b) : a.item.modified > b.item.modified
            }
        }
        return ascending ? s : s.reversed()
    }
}

extension TimeInterval {
    /// "54 min", "1 h 20".
    var storyDuration: String {
        let m = Int((self / 60).rounded())
        return m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(String(format: "%02d", m % 60))")
    }
}
