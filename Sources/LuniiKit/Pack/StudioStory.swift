import Foundation

/// A STUdio pack (`story.json` + `assets/`), compiled into Lunii's binary node tables.
public struct StudioStory: Sendable {
    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
        init(_ m: String) { errorDescription = "story.json invalide : \(m)" }
    }

    public var uuid: UUID
    public var title: String
    public var description: String
    public var formatVersion: Int
    public var packVersion: Int
    public var nightMode: Bool
    /// Asset file names (as referenced in story.json), in index order.
    public var images: [String] = []
    public var sounds: [String] = []

    public var ni = Data()
    public var li = Data()

    /// Pseudo asset name standing for a generated silent sound.
    public static let silence = "\u{0}silence"

    static let nodeSize = 0x2C
    static let niHeaderSize = 0x200

    /// On-device resource name for an index: `000/XXXXXXXX`.
    public static func resourceName(_ index: Int) -> String { String(format: "000/%08X", index) }

    public var ri: Data { Data(images.indices.map { Self.resourceName($0).replacingOccurrences(of: "/", with: "\\") }.joined().utf8) }
    public var si: Data { Data(sounds.indices.map { Self.resourceName($0).replacingOccurrences(of: "/", with: "\\") }.joined().utf8) }

    public init(json data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure("racine") }
        guard var stages = root["stageNodes"] as? [[String: Any]], !stages.isEmpty else { throw Failure("aucun stageNode") }
        // The entry node ("squareOne") comes first, as in STUdio.
        if let i = stages.firstIndex(where: { $0["squareOne"] as? Bool == true }), i > 0 { stages.insert(stages.remove(at: i), at: 0) }
        let actions = root["actionNodes"] as? [[String: Any]] ?? []

        guard let firstID = stages[0]["uuid"] as? String, !firstID.isEmpty else { throw Failure("uuid du premier nœud") }
        // Some hand-made packs use a name instead of a UUID: derive a stable one from it.
        uuid = UUID(flexible: firstID) ?? UUID(nameBased: firstID)
        // Some converters leave placeholders: treat them as "no title" so the catalog's one is used.
        let raw = (root["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = ["MISSING_PACK_TITLE", "MISSING_TITLE", "Untitled"].contains(raw) ? "" : raw
        description = root["description"] as? String ?? ""
        let fmt = (root["format"] as? String) ?? "v1"
        formatVersion = Int(fmt.dropFirst()) ?? 1
        packVersion = Self.int(root["version"]) ?? 1
        nightMode = root["nightModeAvailable"] as? Bool ?? false

        var imageIndex: [String: Int] = [:], soundIndex: [String: Int] = [:]
        for s in stages {
            if let img = s["image"] as? String, imageIndex[img] == nil {
                imageIndex[img] = images.count
                images.append(img)
            }
            // The device needs a sound on every node: STUdio uses a short silence when there is none.
            let snd = (s["audio"] as? String) ?? Self.silence
            if soundIndex[snd] == nil {
                soundIndex[snd] = sounds.count
                sounds.append(snd)
            }
        }

        // li: all action node options, flattened, as stage node indices.
        let stageIndex = Dictionary(stages.enumerated().compactMap { i, s in (s["uuid"] as? String).map { ($0, i) } },
                                    uniquingKeysWith: { a, _ in a })
        var actionStart: [String: (start: Int, count: Int)] = [:]
        var liData = Data()
        var cursor = 0
        for a in actions {
            let options = a["options"] as? [String] ?? []
            if let aid = a["id"] as? String { actionStart[aid] = (cursor, options.count) }
            cursor += options.count
            for o in options { liData.appendLE(Int32(stageIndex[o] ?? -1)) }
        }
        while liData.count < 8 { liData.append(0) }
        li = liData

        // ni: header + one 44-byte record per stage node.
        var niData = Data()
        niData.appendLE(UInt16(formatVersion))
        niData.appendLE(UInt16(packVersion))
        niData.appendLE(UInt32(Self.niHeaderSize))
        niData.appendLE(UInt32(Self.nodeSize))
        niData.appendLE(UInt32(stages.count))
        niData.appendLE(UInt32(images.count))
        niData.appendLE(UInt32(sounds.count))
        niData.append(1) // factory pack flag
        niData.append(Data(count: Self.niHeaderSize - niData.count))

        for s in stages {
            var node = Data()
            node.appendLE(Int32((s["image"] as? String).flatMap { imageIndex[$0] } ?? -1))
            node.appendLE(Int32(soundIndex[(s["audio"] as? String) ?? Self.silence] ?? -1))
            for key in ["okTransition", "homeTransition"] {
                if let t = s[key] as? [String: Any], let aid = t["actionNode"] as? String {
                    guard let a = actionStart[aid] else { throw Failure("actionNode \(aid) introuvable") }
                    node.appendLE(Int32(a.start))
                    node.appendLE(Int32(a.count))
                    node.appendLE(Int32(Self.int(t["optionIndex"]) ?? 0))
                } else {
                    node.append(Data(repeating: 0xFF, count: 12))
                }
            }
            if let c = s["controlSettings"] as? [String: Any] {
                for k in ["wheel", "ok", "home", "pause", "autoplay"] { node.appendLE(UInt16(truncatingIfNeeded: Self.int(c[k]) ?? 0)) }
                node.append(contentsOf: [0, 0])
            }
            node.append(Data(repeating: 0xAA, count: Self.nodeSize - node.count))
            niData.append(node)
        }
        ni = niData
    }

    private static func int(_ v: Any?) -> Int? {
        switch v {
        case let b as Bool: b ? 1 : 0
        case let n as NSNumber: n.intValue
        case let s as String: Int(s)
        default: nil
        }
    }
}
