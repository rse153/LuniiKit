import Foundation

public struct StoryInfo: Sendable, Hashable {
    public var title: String
    public var description: String
    public var author: String?
    public var imageURL: URL?
    public var official: Bool
    /// Extra details from the official catalog (nil/empty for other stories).
    public var subtitle: String?
    public var ageMin: Int?
    public var duration: TimeInterval?
    public var authors: [String] = []
    public var tellers: [String] = []
    public var keywords: [String] = []
    public var nightMode: Bool?

    public init(title: String, description: String, author: String?, imageURL: URL?, official: Bool) {
        self.title = title
        self.description = description
        self.author = author
        self.imageURL = imageURL
        self.official = official
    }

    /// Text searched by the library filter.
    public var searchableText: String {
        ([title, subtitle ?? "", description] + authors + tellers + keywords).joined(separator: " ")
    }
}

/// Story names and pictures: the official Lunii catalog plus a local third-party catalog
/// (filled by STUdio / plain packs, Lunii.QT's DB and STUdio's `unofficial.json` when present).
public final class StoryCatalog: @unchecked Sendable {
    public let paths: AppPaths
    private let lock = NSLock()
    private var official: [UUID: StoryInfo] = [:]
    private var thirdParty: [UUID: StoryInfo] = [:]
    /// Raw third-party entries as saved on disk.
    private var thirdPartyRaw: [String: [String: String]] = [:]

    public init(paths: AppPaths = .standard, loadLegacy: Bool = true) {
        self.paths = paths
        reload(loadLegacy: loadLegacy)
    }

    public var officialCount: Int { lock.withLock { official.count } }
    public var thirdPartyCount: Int { lock.withLock { thirdParty.count } }
    public var hasOfficialCatalog: Bool { officialCount > 0 }

    public func info(for uuid: UUID) -> StoryInfo? {
        lock.withLock { official[uuid] ?? thirdParty[uuid] }
    }

    public func isOfficial(_ uuid: UUID) -> Bool { lock.withLock { official[uuid] != nil } }

    /// Full UUID of a story directory name (Lunii stores only the last 8 hex digits).
    public func resolve(shortID: String) -> UUID? {
        let s = shortID.uppercased()
        return lock.withLock {
            official.keys.first { $0.uuidString.hasSuffix(s) } ?? thirdParty.keys.first { $0.uuidString.hasSuffix(s) }
        }
    }

    public static func normalizedTitle(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "fr_FR"))
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Official stories whose title matches exactly (case, accents and punctuation ignored).
    public func officialUUIDs(titled title: String) -> [UUID] {
        let q = Self.normalizedTitle(title)
        guard !q.isEmpty else { return [] }
        return lock.withLock { official.filter { Self.normalizedTitle($0.value.title) == q }.map(\.key) }
    }

    public func search(_ text: String) -> [(UUID, StoryInfo)] {
        let q = text.lowercased()
        return lock.withLock { Array(official) + Array(thirdParty) }
            .filter { $0.value.title.lowercased().contains(q) || $0.key.uuidString.lowercased().contains(q) }
    }

    // MARK: Loading

    public func reload(loadLegacy: Bool = true) {
        var off: [UUID: StoryInfo] = [:]
        var third: [UUID: StoryInfo] = [:]
        var raw: [String: [String: String]] = [:]

        let officialFiles = [paths.officialDB] + (loadLegacy ? [AppPaths.legacyLuniiQt.appendingPathComponent("official.db")] : [])
        if let data = officialFiles.lazy.compactMap({ try? Data(contentsOf: $0) }).first {
            off = Self.parseOfficial(data)
        }
        var thirdFiles: [URL] = []
        if loadLegacy {
            thirdFiles.append(AppPaths.legacyLuniiQt.appendingPathComponent("third-party.db"))
            thirdFiles.append(AppPaths.userHome.appendingPathComponent(".studio/db/unofficial.json"))
        }
        thirdFiles.append(paths.thirdPartyDB) // ours last: wins over imported ones
        for f in thirdFiles {
            guard let data = try? Data(contentsOf: f),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for value in obj.values {
                guard let v = value as? [String: Any], let s = v["uuid"] as? String, let id = UUID(flexible: s) else { continue }
                let title = v["title"] as? String ?? ""
                let desc = v["description"] as? String ?? ""
                third[id] = StoryInfo(title: title, description: desc, author: v["author"] as? String, imageURL: nil, official: false)
                if f == paths.thirdPartyDB { raw[id.uuidString] = ["uuid": id.uuidString.lowercased(), "title": title, "description": desc] }
            }
        }
        lock.withLock {
            official = off
            thirdParty = third
            thirdPartyRaw = raw
        }
    }

    static func parseOfficial(_ data: Data) -> [UUID: StoryInfo] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        let packs = (obj["response"] as? [String: Any]) ?? obj
        var out: [UUID: StoryInfo] = [:]
        for value in packs.values {
            guard let v = value as? [String: Any], let s = v["uuid"] as? String, let id = UUID(flexible: s) else { continue }
            var title = v["title"] as? String ?? ""
            var desc = v["description"] as? String ?? ""
            var image: URL?
            if let locales = v["locales_available"] as? [String: Any], let infos = v["localized_infos"] as? [String: Any] {
                let preferred = ["fr_FR", "fr", "en_GB", "en_US"].first { locales[$0] != nil } ?? locales.keys.sorted().first
                if let loc = preferred, let info = infos[loc] as? [String: Any] {
                    title = info["title"] as? String ?? title
                    desc = info["description"] as? String ?? desc
                    if let img = info["image"] as? [String: Any], let path = img["image_url"] as? String {
                        image = URL(string: "https://storage.googleapis.com/lunii-data-prod" + path)
                    }
                }
            }
            func names(_ key: String) -> [String] {
                ((v[key] as? [String: Any]) ?? [:]).sorted { $0.key < $1.key }
                    .compactMap { ($0.value as? [String: Any])?["name"] as? String }
            }
            var info = StoryInfo(title: title, description: stripHTML(desc), author: names("authors").first, imageURL: image, official: true)
            info.authors = names("authors")
            info.tellers = names("tellers")
            info.keywords = (v["keywords"] as? String ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let a = v["age_min"] as? Int, a >= 0 { info.ageMin = a }
            if let d = v["duration"] as? Double, d > 0 { info.duration = d / 1000 }
            info.nightMode = v["night_mode_playable"] as? Bool
            if let loc = (v["locales_available"] as? [String: Any]).flatMap({ l in ["fr_FR", "fr", "en_GB", "en_US"].first { l[$0] != nil } }),
               let sub = ((v["localized_infos"] as? [String: Any])?[loc] as? [String: Any])?["subtitle"] as? String, !sub.isEmpty {
                info.subtitle = sub
            } else if let sub = v["subtitle"] as? String, !sub.isEmpty { info.subtitle = sub }
            out[id] = info
        }
        return out
    }

    public static func stripHTML(_ s: String) -> String {
        guard s.contains("<") else { return s }
        let noTags = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return noTags.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Third-party entries

    public func addThirdParty(uuid: UUID, title: String?, description: String?, thumbnail: Data?) {
        guard !isOfficial(uuid) else { return }
        lock.withLock {
            let t = title ?? thirdParty[uuid]?.title ?? ""
            let d = description ?? thirdParty[uuid]?.description ?? ""
            thirdParty[uuid] = StoryInfo(title: t, description: d, author: nil, imageURL: nil, official: false)
            thirdPartyRaw[uuid.uuidString] = ["uuid": uuid.uuidString.lowercased(), "title": t, "description": d]
            paths.ensure(paths.root)
            if let data = try? JSONSerialization.data(withJSONObject: thirdPartyRaw, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: paths.thirdPartyDB, options: .atomic)
            }
        }
        if let thumbnail { storeThumbnail(thumbnail, for: uuid) }
    }

    /// Imports STUdio's `unofficial.json` (titles + data-URL thumbnails).
    @discardableResult
    public func importStudioDatabase(_ url: URL) throws -> Int {
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        guard obj["response"] == nil else { throw CocoaError(.fileReadCorruptFile) }
        var n = 0
        for value in obj.values {
            guard let v = value as? [String: Any], let s = v["uuid"] as? String, let id = UUID(flexible: s) else { continue }
            var thumb: Data?
            if let img = v["image"] as? String, let comma = img.firstIndex(of: ",") {
                thumb = Data(base64Encoded: String(img[img.index(after: comma)...]))
            }
            addThirdParty(uuid: id, title: v["title"] as? String, description: v["description"] as? String, thumbnail: thumb)
            n += 1
        }
        return n
    }

    // MARK: Official catalog

    public func refreshOfficial(session: URLSession = .shared) async throws {
        var tokenReq = URLRequest(url: URL(string: "https://server-auth-prod.lunii.com/guest/create")!)
        tokenReq.timeoutInterval = 30
        let (tokenData, _) = try await session.data(for: tokenReq)
        guard let t = try JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let token = ((t["response"] as? [String: Any])?["token"] as? [String: Any])?["server"] as? String
        else { throw URLError(.badServerResponse) }
        var req = URLRequest(url: URL(string: "https://server-data-prod.lunii.com/v2/packs")!)
        req.timeoutInterval = 30
        req.setValue("luniistore_desktop", forHTTPHeaderField: "Application-Sender")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(token, forHTTPHeaderField: "X-AUTH-TOKEN")
        let (data, response) = try await session.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let packs = obj["response"] else { throw URLError(.badServerResponse) }
        let body = try JSONSerialization.data(withJSONObject: packs)
        guard !Self.parseOfficial(body).isEmpty else { throw URLError(.cannotParseResponse) }
        paths.ensure(paths.root)
        try body.write(to: paths.officialDB, options: .atomic)
        reload()
    }

    // MARK: Thumbnails

    private func thumbnailURL(_ uuid: UUID) -> URL { paths.thumbnails.appendingPathComponent(uuid.uuidString) }

    public func storeThumbnail(_ data: Data, for uuid: UUID) {
        paths.ensure(paths.thumbnails)
        try? data.write(to: thumbnailURL(uuid), options: .atomic)
    }

    public func storeThumbnailIfMissing(_ data: Data, for uuid: UUID) {
        if !FileManager.default.fileExists(atPath: thumbnailURL(uuid).path) { storeThumbnail(data, for: uuid) }
    }

    public func cachedThumbnail(for uuid: UUID) -> Data? {
        if let d = try? Data(contentsOf: thumbnailURL(uuid)) { return d }
        return try? Data(contentsOf: AppPaths.legacyLuniiQt.appendingPathComponent("cache/\(uuid.uuidString)"))
    }

    public func thumbnail(for uuid: UUID, session: URLSession = .shared) async -> Data? {
        if let d = cachedThumbnail(for: uuid) { return d }
        guard let url = info(for: uuid)?.imageURL,
              let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        storeThumbnail(data, for: uuid)
        return data
    }
}
