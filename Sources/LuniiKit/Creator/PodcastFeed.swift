import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A podcast's RSS feed: its title, picture and audio episodes, newest first.
public struct PodcastFeed: Sendable {
    public struct Item: Identifiable, Hashable, Sendable {
        public var title: String
        public var audioURL: URL
        public var guid: String
        public var date: Date?
        public var duration: TimeInterval?
        /// The episode's web page.
        public var link: URL?
        public var id: String { guid }

        /// Announcements rather than stories: trailers, "find all episodes on our app", very short clips.
        public var isPromo: Bool {
            if let d = duration, d < 90 { return true }
            let t = title.lowercased()
            return ["bande-annonce", "bande annonce", "teaser", "trailer", "retrouvez", "bientôt de nouveaux", "nouvelle saison"]
                .contains { t.contains($0) }
        }
    }

    public var title: String
    public var description: String
    public var imageURL: URL?
    /// Newest first, or in story order for a serial (see `isSerial`).
    public var items: [Item]
    /// A story told in episodes, to be heard in order (`<itunes:type>serial</itunes:type>`, Radio France series).
    public var isSerial = false

    public enum Failure: Error, LocalizedError {
        case notAFeed
        case busy
        public var errorDescription: String? {
            switch self {
            case .notAFeed: "Ce lien n'est pas un flux de podcast (RSS) avec des épisodes audio."
            case .busy: "Le site du podcast est surchargé ou limite les demandes : réessaie dans une minute."
            }
        }
    }

    /// Loads a podcast from a feed URL, an Apple Podcasts link, or a web page that links to its feed
    /// (radiofrance.fr podcast pages, and Radio France series, whose episodes live in another podcast's feed).
    /// Returns the feed and the URL to keep for fetching new episodes later.
    public static func load(_ url: URL, session: URLSession = .shared) async throws -> (PodcastFeed, URL) {
        if let apple = try await applePodcastsFeed(url, session: session) { return (try parse(try await fetch(apple, session: session)), apple) }
        let data = try await fetch(url, session: session)
        if let feed = try? parse(data) { return (feed, url) }
        let html = String(decoding: data, as: UTF8.self)
        // The page's own feed, when it declares one.
        // (Radio France leaves some feeds with a single "find all episodes in our app" item: not a podcast.)
        let radioFrance = url.host?.hasSuffix("radiofrance.fr") == true
        func usable(_ f: PodcastFeed) -> Bool { !radioFrance || f.items.contains { !$0.isPromo } }
        if let own = linkedFeed(in: html, base: url), own != url, let feed = try? parse(try await fetch(own, session: session)), usable(feed) {
            return (feed, own)
        }
        if let series = RadioFrance.series(in: html, page: url),
           let feed = try? await RadioFrance.load(series, page: url, firstPage: html, session: session) {
            return (feed, url)
        }
        if let found = discover(in: html, base: url), found != url, let feed = try? parse(try await fetch(found, session: session)), usable(feed) {
            return (feed, found)
        }
        // Radio France podcasts and series without a feed: episodes listed in the pages.
        if radioFrance {
            return (try await RadioFrance.loadEmbedded(page: url, html: html, session: session), url)
        }
        throw Failure.notAFeed
    }

    /// Episode title for a menu: without the series name and "3/10" a serial repeats in every title
    /// ("Tina et les boucliers de Mars 3/10 : Le complot" → "Le complot").
    public func menuTitle(_ item: Item) -> String {
        var t = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, t.lowercased().hasPrefix(name.lowercased()) { t = String(t.dropFirst(name.count)) }
        if let r = t.range(of: #"^[\s,:–·-]*((épisode|ep\.?)\s*\d+(\s*/\s*\d+)?|\(?\d+\s*/\s*\d+\)?)?[\s,:.–·-]*"#, options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? item.title : t
    }

    /// podcasts.apple.com/…/id123 → the feed URL, through the public iTunes lookup.
    static func applePodcastsFeed(_ url: URL, session: URLSession) async throws -> URL? {
        guard url.host?.contains("podcasts.apple.com") == true,
              let r = url.absoluteString.range(of: #"id(\d+)"#, options: .regularExpression) else { return nil }
        let id = url.absoluteString[r].dropFirst(2)
        let data = try await fetch(URL(string: "https://itunes.apple.com/lookup?id=\(id)&entity=podcast")!, session: session)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let feed = ((json?["results"] as? [[String: Any]])?.first?["feedUrl"] as? String).flatMap(URL.init(string:)) else {
            throw Failure.notAFeed
        }
        return feed
    }

    static func fetch(_ url: URL, session: URLSession) async throws -> Data {
        // The system's default User-Agent: some hosts (Radio France) stall requests with a made-up one.
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let (data, response) = try await session.data(for: req)
        if let code = (response as? HTTPURLResponse)?.statusCode, code == 429 || code == 503 {
            throw Failure.busy
        }
        return data
    }

    /// `<link type="application/rss+xml" href=…>` in an HTML page.
    static func linkedFeed(in html: String, base: URL) -> URL? {
        guard let r = html.range(of: #"<link[^>]+application/(rss|atom)\+xml[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
              let h = html[r].range(of: #"href="[^"]+""#, options: .regularExpression) else { return nil }
        let href = html[r][h].dropFirst(6).dropLast()
        return URL(string: String(href).replacingOccurrences(of: "&amp;", with: "&"), relativeTo: base)?.absoluteURL
    }

    /// Feed link in an HTML page: `<link type="application/rss+xml">`, else a Radio France podcast feed.
    static func discover(in html: String, base: URL) -> URL? {
        let patterns = [#"<link[^>]+application/(rss|atom)\+xml[^>]*>"#]
        for p in patterns {
            if let r = html.range(of: p, options: [.regularExpression, .caseInsensitive]),
               let h = html[r].range(of: #"href="[^"]+""#, options: .regularExpression) {
                let href = html[r][h].dropFirst(6).dropLast()
                if let u = URL(string: String(href).replacingOccurrences(of: "&amp;", with: "&"), relativeTo: base) { return u.absoluteURL }
            }
        }
        // Radio France pages: the current feed is podcast_<uuid>.xml (older rss_NNN.xml links redirect to it).
        for p in [#"https://radiofrance-podcast\.net/podcast09/podcast_[0-9a-f-]+\.xml"#, #"https?://radiofrance-podcast\.net/podcast09/rss_\d+\.xml"#] {
            if let r = html.range(of: p, options: .regularExpression) { return URL(string: String(html[r])) }
        }
        return nil
    }

    public static func parse(_ data: Data) throws -> PodcastFeed {
        let d = FeedDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = d
        parser.shouldProcessNamespaces = false
        guard parser.parse() || !d.items.isEmpty, !d.items.isEmpty else { throw Failure.notAFeed }
        let serial = d.channelType.lowercased() == "serial"
        let items = d.items.sorted { serial ? ($0.date ?? .distantPast) < ($1.date ?? .distantPast) : ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return PodcastFeed(title: d.channelTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                           description: d.channelDescription.trimmingCharacters(in: .whitespacesAndNewlines),
                           imageURL: d.channelImage, items: items, isSerial: serial)
    }

    /// "01:02:03", "62:03" or seconds.
    static func duration(_ s: String) -> TimeInterval? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    static let dateFormats: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = $0
        return f
    }
}

private final class FeedDelegate: NSObject, XMLParserDelegate {
    var channelTitle = "", channelDescription = "", channelType = ""
    var channelImage: URL?
    var items: [PodcastFeed.Item] = []

    private var inItem = false, inImage = false
    private var text = ""
    private var title = "", guid = "", pubDate = "", duration = "", link = ""
    private var audio: URL?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "item", "entry":
            inItem = true
            title = ""; guid = ""; pubDate = ""; duration = ""; link = ""; audio = nil
        case "image" where !inItem: inImage = true
        case "itunes:image" where !inItem:
            if channelImage == nil || attributes["href"] != nil, let h = attributes["href"] { channelImage = URL(string: h) }
        case "enclosure" where inItem:
            if let u = attributes["url"].flatMap(URL.init(string:)),
               (attributes["type"] ?? "audio").hasPrefix("audio") || ["mp3", "m4a", "aac", "ogg", "opus"].contains(u.pathExtension.lowercased()) {
                audio = u
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inItem {
            switch name {
            case "title": title = t
            case "guid": guid = t
            case "pubDate": pubDate = t
            case "itunes:duration": duration = t
            case "link": link = t
            case "item", "entry":
                inItem = false
                if let audio {
                    let date = PodcastFeed.dateFormats.lazy.compactMap { $0.date(from: self.pubDate) }.first
                    items.append(.init(title: title.isEmpty ? audio.deletingPathExtension().lastPathComponent : title,
                                       audioURL: audio, guid: guid.isEmpty ? audio.absoluteString : guid,
                                       date: date, duration: PodcastFeed.duration(duration), link: URL(string: link)))
                }
            default: break
            }
        } else {
            switch name {
            case "title" where !inImage && channelTitle.isEmpty: channelTitle = t
            case "description" where channelDescription.isEmpty, "itunes:summary" where channelDescription.isEmpty: channelDescription = t
            case "url" where inImage && channelImage == nil: channelImage = URL(string: t)
            case "itunes:type": channelType = t
            case "image": inImage = false
            default: break
            }
        }
        text = ""
    }
}
