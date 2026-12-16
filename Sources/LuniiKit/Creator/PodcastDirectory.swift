import Foundation

/// A podcast to pick from a catalog: enough to show it, and a link `PodcastFeed.load` understands.
public struct PodcastShow: Identifiable, Hashable, Sendable {
    public var title: String
    public var author: String?
    public var imageURL: URL?
    /// Feed, Apple Podcasts or radiofrance.fr page.
    public var link: URL
    /// Section in the catalog (the station for Radio France).
    public var group: String?
    public var id: String { link.absoluteString }

    public init(title: String, author: String? = nil, imageURL: URL? = nil, link: URL, group: String? = nil) {
        self.title = title
        self.author = author
        self.imageURL = imageURL
        self.link = link
        self.group = group
    }
}

/// Where podcasts are found: Radio France's children's catalog, Apple Podcasts' chart and search.
public enum PodcastDirectory {
    public static let radioFranceKidsPage = URL(string: "https://www.radiofrance.fr/podcasts/enfants")!

    /// Every podcast and series of Radio France's children's page ("Mon petit France Inter"), grouped by station.
    public static func radioFranceKids(session: URLSession = .shared) async throws -> [PodcastShow] {
        let html = String(decoding: try await PodcastFeed.fetch(radioFranceKidsPage, session: session), as: UTF8.self)
        return RadioFrance.shows(in: html)
    }

    /// Apple Podcasts' top "Kids & Family" podcasts in France.
    public static func appleKidsChart(session: URLSession = .shared) async throws -> [PodcastShow] {
        let url = URL(string: "https://itunes.apple.com/fr/rss/toppodcasts/limit=100/genre=1305/json")!
        let json = try JSONSerialization.jsonObject(with: try await PodcastFeed.fetch(url, session: session)) as? [String: Any]
        let entries = (json?["feed"] as? [String: Any])?["entry"] as? [[String: Any]] ?? []
        return entries.compactMap { e in
            func label(_ k: String) -> String? { (e[k] as? [String: Any])?["label"] as? String }
            guard let name = label("im:name"),
                  let id = ((e["id"] as? [String: Any])?["attributes"] as? [String: Any])?["im:id"] as? String,
                  let link = URL(string: "https://podcasts.apple.com/fr/podcast/id\(id)") else { return nil }
            let image = (e["im:image"] as? [[String: Any]])?.last?["label"] as? String
            return PodcastShow(title: name, author: label("im:artist"), imageURL: image.flatMap(URL.init(string:)), link: link, group: "Top Enfants et famille")
        }
    }

    /// Searches Apple Podcasts' directory (any podcast with a public feed).
    public static func search(_ term: String, session: URLSession = .shared) async throws -> [PodcastShow] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [.init(name: "term", value: term), .init(name: "entity", value: "podcast"),
                        .init(name: "country", value: "fr"), .init(name: "limit", value: "50")]
        let json = try JSONSerialization.jsonObject(with: try await PodcastFeed.fetch(c.url!, session: session)) as? [String: Any]
        return (json?["results"] as? [[String: Any]] ?? []).compactMap { r in
            guard let name = r["collectionName"] as? String, let feed = (r["feedUrl"] as? String).flatMap(URL.init(string:)) else { return nil }
            let image = (r["artworkUrl600"] ?? r["artworkUrl100"]) as? String
            return PodcastShow(title: name, author: r["artistName"] as? String, imageURL: image.flatMap(URL.init(string:)), link: feed, group: "Recherche")
        }
    }
}

/// radiofrance.fr pages: the children's catalog, podcast pages and series.
public enum RadioFrance {
    static let stations = ["franceinter": "France Inter", "francemusique": "France Musique", "franceculture": "France Culture",
                           "fip": "FIP", "mouv": "Mouv'", "francebleu": "ici", "ici": "ici", "radiofrance": "Sélections Radio France"]
    static let base = URL(string: "https://www.radiofrance.fr")!

    /// Podcast cards of a catalog page, in page order, without duplicates.
    static func shows(in html: String) -> [PodcastShow] {
        var seen = Set<String>()
        var out: [PodcastShow] = []
        let pattern = #"<a href="(/([a-z]+)/podcasts/[a-z0-9-]+)"[^>]*aria-label="([^"]+)""#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let path = ns.substring(with: m.range(at: 1)), station = ns.substring(with: m.range(at: 2))
            guard let name = stations[station], seen.insert(path).inserted, let link = URL(string: path, relativeTo: base)?.absoluteURL else { continue }
            let title = decodeEntities(ns.substring(with: m.range(at: 3))).trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(PodcastShow(title: title, link: link, group: name))
        }
        return out
    }

    /// A series (or a selection) page lists episodes that belong to other podcasts (its parents).
    struct Series: Equatable {
        var name: String
        var summary: String
        var imageURL: URL?
        var parents: [URL]
        var episodes: [String]
    }

    static func episodeLinks(in html: String) -> [(podcast: String, path: String)] {
        guard let re = try? NSRegularExpression(pattern: #"/([a-z]+/podcasts/([a-z0-9-]+))/[a-z0-9-]+-\d{5,}"#) else { return [] }
        let ns = html as NSString
        var seen = Set<String>()
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let path = ns.substring(with: m.range)
            guard seen.insert(path).inserted else { return nil }
            return ("/" + ns.substring(with: m.range(at: 1)), path)
        }
    }

    static func series(in html: String, page: URL) -> Series? {
        guard page.host?.hasSuffix("radiofrance.fr") == true else { return nil }
        let links = episodeLinks(in: html)
        let own = page.path
        // A podcast page lists its own episodes; a series page only episodes of other podcasts.
        guard !links.isEmpty, !links.contains(where: { $0.podcast == own }) else { return nil }
        var parentPaths: [String] = []
        for l in links where !parentPaths.contains(l.podcast) { parentPaths.append(l.podcast) }
        let ld = jsonLD(html)
        var name = (ld?["name"] as? String) ?? metaContent("og:title", in: html) ?? page.lastPathComponent
        if let r = name.range(of: " : un podcast") { name = String(name[..<r.lowerBound]) }
        let image = ((ld?["image"] as? [String: Any])?["url"] as? String) ?? metaContent("og:image", in: html)
        return Series(name: decodeEntities(name.trimmingCharacters(in: .whitespaces)),
                      summary: decodeEntities((ld?["abstract"] as? String) ?? ""),
                      imageURL: image.flatMap(URL.init(string:)),
                      parents: parentPaths.prefix(8).compactMap { URL(string: $0, relativeTo: base)?.absoluteURL },
                      episodes: links.map(\.path))
    }

    /// The series' episodes, taken from the parent podcast's feed, in story order.
    static func load(_ series: Series, page: URL, firstPage: String, session: URLSession) async throws -> PodcastFeed {
        var paths = series.episodes
        // Long series are split over several pages (?p=2…).
        for n in 2...20 {
            guard var c = URLComponents(url: page, resolvingAgainstBaseURL: false) else { break }
            c.queryItems = [.init(name: "p", value: "\(n)")]
            guard let url = c.url, let data = try? await PodcastFeed.fetch(url, session: session),
                  let more = self.series(in: String(decoding: data, as: UTF8.self), page: page) else { break }
            let new = more.episodes.filter { !paths.contains($0) }
            if new.isEmpty { break }
            paths += new
        }
        let wanted = Set(paths)
        var items: [PodcastFeed.Item] = []
        var parentImage: URL?
        for parent in series.parents {
            guard let (feed, _) = try? await PodcastFeed.load(parent, session: session) else { continue }
            parentImage = parentImage ?? feed.imageURL
            var found = feed.items.filter { $0.link.map { wanted.contains($0.path) } ?? false }
            if found.isEmpty, series.parents.count == 1 {
                // Older feeds without episode links: match the series name in titles.
                let key = series.name.lowercased()
                found = feed.items.filter { $0.title.lowercased().contains(key) }
            }
            items += found
        }
        guard !items.isEmpty else { throw PodcastFeed.Failure.notAFeed }
        // One series: story order. A selection of several podcasts: the page's order.
        if series.parents.count == 1 {
            items.sort { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        } else {
            let order = Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            items.sort { (order[$0.link?.path ?? ""] ?? .max) < (order[$1.link?.path ?? ""] ?? .max) }
        }
        return PodcastFeed(title: series.name, description: series.summary, imageURL: series.imageURL ?? parentImage,
                           items: items, isSerial: series.parents.count == 1)
    }

    // MARK: Pages without a feed (episodes embedded in the page, audio from the site's player API)

    struct Embedded: Equatable {
        var id: String
        var title: String
        var date: Date?
        var duration: TimeInterval?
        var concept: String?
    }

    /// Episodes described in a page's data (`{__typename:"Expression",…,type:"episode"}`), in page order,
    /// keeping those of the podcast most of them belong to (not the recommendations).
    static func embeddedEpisodes(in html: String) -> [Embedded] {
        func capture(_ pattern: String, in s: Substring) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: String(s), range: NSRange(location: 0, length: (String(s) as NSString).length)),
                  m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: String(s)) else { return nil }
            return String(String(s)[r])
        }
        var out: [Embedded] = []
        var seen = Set<String>()
        for chunk in html.components(separatedBy: #"{__typename:"Expression""#).dropFirst() {
            let c = chunk.prefix(4000)
            guard c.prefix(400).contains(#"type:"episode""#),
                  let id = capture(#"[,{]id:"([0-9a-f-]{36})""#, in: c), seen.insert(id).inserted else { continue }
            let raw = capture(#"titleProps:\{[^}]*?title:"((?:[^"\\]|\\.)*)""#, in: c) ?? ""
            let title = (try? JSONSerialization.jsonObject(with: Data("\"\(raw)\"".utf8), options: .fragmentsAllowed) as? String) ?? raw
            out.append(Embedded(id: id, title: decodeEntities(title).trimmingCharacters(in: .whitespacesAndNewlines),
                                date: capture(#"startDate:(\d+)"#, in: c).flatMap(Double.init).map(Date.init(timeIntervalSince1970:)),
                                duration: capture(#"duration:(\d+)"#, in: c).flatMap(Double.init),
                                concept: capture(#"conceptId:"([0-9a-f-]{36})""#, in: c)))
        }
        let counts = Dictionary(grouping: out.compactMap(\.concept), by: { $0 }).mapValues(\.count)
        guard let main = counts.max(by: { $0.value < $1.value })?.key else { return out }
        return out.filter { $0.concept == nil || $0.concept == main }
    }

    /// Season pages a podcast page links to ("serie-<this podcast>-saison-1"…), in page order.
    static func seasonLinks(in html: String, page: URL) -> [URL] {
        let slug = page.lastPathComponent
        guard let re = try? NSRegularExpression(pattern: #"href="(/[a-z]+/podcasts/serie-[a-z0-9-]+)""#) else { return [] }
        let ns = html as NSString
        var out: [URL] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let path = ns.substring(with: m.range(at: 1))
            guard path.contains(slug), path != page.path, let u = URL(string: path, relativeTo: base)?.absoluteURL, !out.contains(u) else { continue }
            out.append(u)
        }
        // Season 1 first, whatever order the page shows them in.
        func number(_ u: URL) -> Int {
            guard let r = u.lastPathComponent.range(of: #"saison-(\d+)"#, options: .regularExpression) else { return 0 }
            return Int(u.lastPathComponent[r].dropFirst("saison-".count)) ?? 0
        }
        return out.enumerated().sorted { (number($0.element), $0.offset) < (number($1.element), $1.offset) }.map(\.element)
    }

    /// "Écouter Les Aventures du Petit Nicolas sur France Culture" → "Les Aventures du Petit Nicolas".
    static func cleanTitle(_ raw: String) -> String {
        var name = decodeEntities(raw).trimmingCharacters(in: .whitespaces)
        if let r = name.range(of: " : un podcast") { name = String(name[..<r.lowerBound]) }
        if name.hasPrefix("Écouter ") { name = String(name.dropFirst("Écouter ".count)) }
        if let r = name.range(of: #" sur (France Inter|France Culture|France Musique|FIP|Mouv'|ici|franceinfo|Radio France)$"#, options: .regularExpression) {
            name = String(name[..<r.lowerBound])
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// The audio of an episode, from the site's player API (MP3 preferred: no conversion needed).
    static func audio(of id: String, session: URLSession) async -> URL? {
        guard let url = URL(string: "https://www.radiofrance.fr/transistor/aod/\(id)") else { return nil }
        // The site slows down clients asking a lot: try again a little later.
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt) * 1.5)) }
            guard let data = try? await PodcastFeed.fetch(url, session: session),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sources = json["sources"] as? [[String: Any]] else { continue }
            let urls = sources.compactMap { $0["url"] as? String }
            return (urls.first { $0.hasSuffix(".mp3") } ?? urls.first).flatMap(URL.init(string:))
        }
        return nil
    }

    /// A podcast or series without a feed: episodes from its pages (or its seasons' pages), in story order.
    static func loadEmbedded(page: URL, html: String, session: URLSession) async throws -> PodcastFeed {
        let seasons = seasonLinks(in: html, page: page)
        var episodes: [Embedded] = []
        func add(_ list: [Embedded]) -> Bool {
            let new = list.filter { e in !episodes.contains { $0.id == e.id } }
            episodes += new
            return !new.isEmpty
        }
        for p in seasons.isEmpty ? [page] : seasons {
            let first = p == page ? html : String(decoding: (try? await PodcastFeed.fetch(p, session: session)) ?? Data(), as: UTF8.self)
            guard add(embeddedEpisodes(in: first)) else { continue }
            // Long lists are split over several pages (?p=2…).
            for n in 2...20 {
                guard var c = URLComponents(url: p, resolvingAgainstBaseURL: false) else { break }
                c.queryItems = [.init(name: "p", value: "\(n)")]
                guard let url = c.url, let data = try? await PodcastFeed.fetch(url, session: session),
                      add(embeddedEpisodes(in: String(decoding: data, as: UTF8.self))) else { break }
            }
        }
        guard !episodes.isEmpty else { throw PodcastFeed.Failure.notAFeed }
        // Audio addresses, a few at a time.
        var resolved: [String: URL] = [:]
        try await withThrowingTaskGroup(of: (String, URL?).self) { group in
            var pending = episodes.map(\.id)[...]
            for _ in 0..<min(6, pending.count) {
                let id = pending.removeFirst()
                group.addTask { (id, await audio(of: id, session: session)) }
            }
            while let (id, url) = try await group.next() {
                resolved[id] = url
                if let next = pending.popFirst() { group.addTask { (next, await audio(of: next, session: session)) } }
            }
        }
        let items = episodes.compactMap { e -> PodcastFeed.Item? in
            guard let a = resolved[e.id] else { return nil }
            return PodcastFeed.Item(title: e.title, audioURL: a, guid: e.id, date: e.date, duration: e.duration)
        }
        guard !items.isEmpty else { throw PodcastFeed.Failure.notAFeed }
        let ld = jsonLD(html)
        let name = cleanTitle((ld?["name"] as? String) ?? metaContent("og:title", in: html) ?? page.lastPathComponent)
        let image = ((ld?["image"] as? [String: Any])?["url"] as? String) ?? metaContent("og:image", in: html)
        // Pages list episodes in story order (their dates don't always follow it).
        return PodcastFeed(title: name,
                           description: decodeEntities((ld?["abstract"] as? String) ?? metaContent("og:description", in: html) ?? ""),
                           imageURL: image.flatMap(URL.init(string:)), items: items, isSerial: true)
    }

    /// The picture of a radiofrance.fr page (for catalog cards).
    public static func image(of page: URL, session: URLSession = .shared) async -> URL? {
        guard let data = try? await PodcastFeed.fetch(page, session: session) else { return nil }
        return metaContent("og:image", in: String(decoding: data, as: UTF8.self)).flatMap(URL.init(string:))
    }

    static func jsonLD(_ html: String) -> [String: Any]? {
        guard let re = try? NSRegularExpression(pattern: #"<script type="application/ld\+json">(.*?)</script>"#, options: .dotMatchesLineSeparators) else { return nil }
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(ns.substring(with: m.range(at: 1)).utf8)) as? [String: Any] else { continue }
            for g in (obj["@graph"] as? [[String: Any]]) ?? [obj] {
                if let main = g["mainEntity"] as? [String: Any], main["@type"] as? String == "PodcastSeries" { return main }
            }
        }
        return nil
    }

    static func metaContent(_ property: String, in html: String) -> String? {
        let p = #"<meta[^>]+property=""# + NSRegularExpression.escapedPattern(for: property) + #""[^>]+content="([^"]+)""#
        guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) else { return nil }
        return decodeEntities((html as NSString).substring(with: m.range(at: 1)))
    }

    static func decodeEntities(_ s: String) -> String {
        var out = s
        for (k, v) in ["&amp;": "&", "&#39;": "'", "&#x27;": "'", "&quot;": "\"", "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "&rsquo;": "’"] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out
    }
}
