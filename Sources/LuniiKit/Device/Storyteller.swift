import Foundation

/// A story installed on a device.
public struct DeviceStory: Identifiable, Hashable, Sendable {
    public var uuid: UUID
    public var hidden: Bool
    public var nightMode: Bool
    public var id: UUID { uuid }
}

public struct ProgressEvent: Sendable {
    public var message: String
    public var completed: Int
    public var total: Int
}

public typealias ProgressHandler = @Sendable (ProgressEvent) -> Void

public enum StorytellerError: Error, LocalizedError {
    case notAStoryteller(URL)
    case alreadyInstalled(String)
    case notEnoughSpace(needed: Int64, available: Int64)
    case incompatible(String)
    case missingKeys(String)
    case storyNotFound(String)
    case integrity(String)
    case exportForbidden(String)

    public var errorDescription: String? {
        switch self {
        case .notAStoryteller(let u): "« \(u.path) » n'est ni une Lunii ni une Flam (aucun fichier .md / .mdf)."
        case .alreadyInstalled(let n): "« \(n) » est déjà installée."
        case .notEnoughSpace(let n, let a):
            "Pas assez de place : il faut \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)), il reste \(ByteCountFormatter.string(fromByteCount: a, countStyle: .file))."
        case .incompatible(let m), .missingKeys(let m), .integrity(let m), .exportForbidden(let m): m
        case .storyNotFound(let id): "Histoire introuvable sur l'appareil : \(id)"
        }
    }
}

public struct InstallOptions: Sendable {
    /// Re-encode every sound with loudness normalization (needs ffmpeg).
    public var normalizeVolume = false
    public init(normalizeVolume: Bool = false) { self.normalizeVolume = normalizeVolume }
}

/// A Lunii (v1, v2, v3) or Flam mounted on this Mac.
public final class Storyteller: @unchecked Sendable {
    public enum Device: Sendable {
        case lunii(LuniiMetadata)
        case flam(FlamMetadata)
    }

    public let root: URL
    public private(set) var device: Device
    public private(set) var stories: [DeviceStory] = []
    /// Lunii only (`.cfg`).
    public private(set) var config: LuniiConfig?

    // MARK: Opening

    public static func isStoryteller(_ root: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: root.appendingPathComponent(".md").path)
            || fm.fileExists(atPath: root.appendingPathComponent(".mdf").path)
    }

    public init(root: URL, keys: KeyStore = KeyStore()) throws {
        self.root = root
        let md = root.appendingPathComponent(".md"), mdf = root.appendingPathComponent(".mdf")
        if let data = try? Data(contentsOf: md) {
            device = .lunii(try LuniiMetadata.parse(data, keys: keys))
            config = (try? Data(contentsOf: root.appendingPathComponent(".cfg"))).map(LuniiConfig.init(data:)) ?? LuniiConfig()
        } else if let data = try? Data(contentsOf: mdf) {
            let meta = try FlamMetadata.parse(data)
            keys.backupMetadataIfNeeded(data, serial: meta.serial, version: 0)
            device = .flam(meta)
        } else {
            throw StorytellerError.notAStoryteller(root)
        }
        stories = readIndex()
    }

    public var isFlam: Bool { if case .flam = device { true } else { false } }

    /// Re-reads the index (after the card was changed outside of this object).
    public func reload() throws {
        stories = readIndex()
        if !isFlam { config = (try? Data(contentsOf: root.appendingPathComponent(".cfg"))).map(LuniiConfig.init(data:)) ?? LuniiConfig() }
    }

    public var modelName: String {
        switch device {
        case .lunii(let m): m.model.rawValue
        case .flam: "Flam"
        }
    }

    public var serial: String {
        switch device {
        case .lunii(let m): m.serial
        case .flam(let m): m.serial
        }
    }

    public var firmware: String {
        switch device {
        case .lunii(let m): m.firmware
        case .flam(let m): "\(m.firmwareMain) (comm \(m.firmwareComm))"
        }
    }

    /// Why stories can't be installed, if they can't.
    public var installBlocker: String? {
        switch device {
        case .lunii(let m) where !m.canInstall:
            "Clés de chiffrement de cette Lunii v3 introuvables : l'installation est impossible. Importe le fichier de clés de l'appareil."
        default: nil
        }
    }

    public var supportsNightMode: Bool { !isFlam }

    public var volumeName: String {
        let v = try? root.resourceValues(forKeys: [.volumeNameKey, .isVolumeKey])
        return v?.isVolume == true ? (v?.volumeName ?? root.lastPathComponent) : root.lastPathComponent
    }

    public var freeSpace: Int64 {
        let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return Int64(v?.volumeAvailableCapacity ?? 0)
    }

    public var totalSpace: Int64 {
        Int64((try? root.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity) ?? 0)
    }

    // MARK: Layout

    private var contentDir: URL { root.appendingPathComponent(isFlam ? "str" : ".content", isDirectory: true) }
    private var hiddenDir: URL { root.appendingPathComponent(isFlam ? "str.hidden" : ".content.hidden", isDirectory: true) }

    private func dirName(_ uuid: UUID) -> String { isFlam ? uuid.uuidString.lowercased() : uuid.shortID }

    public func directory(of story: DeviceStory) -> URL {
        (story.hidden ? hiddenDir : contentDir).appendingPathComponent(dirName(story.uuid), isDirectory: true)
    }

    public func story(matching query: String) throws -> DeviceStory {
        let q = query.replacingOccurrences(of: "-", with: "").uppercased()
        let found = stories.filter { $0.uuid.uuidString.replacingOccurrences(of: "-", with: "").contains(q) }
        guard found.count == 1 else {
            throw found.isEmpty ? StorytellerError.storyNotFound(query)
                : StorytellerError.incompatible("« \(query) » correspond à \(found.count) histoires : précise l'UUID.")
        }
        return found[0]
    }

    // MARK: Index

    private func readIndex() -> [DeviceStory] {
        var seen = Set<UUID>()
        var out: [DeviceStory] = []
        func add(_ ids: [UUID], hidden: Bool) {
            for id in ids where seen.insert(id).inserted {
                var s = DeviceStory(uuid: id, hidden: hidden, nightMode: false)
                if !isFlam { s.nightMode = FileManager.default.fileExists(atPath: directory(of: s).appendingPathComponent("nm").path) }
                out.append(s)
            }
        }
        if isFlam {
            let lib = root.appendingPathComponent("etc/library")
            func lines(_ name: String) -> [UUID] {
                guard let t = try? String(contentsOf: lib.appendingPathComponent(name), encoding: .utf8) else { return [] }
                return t.split(whereSeparator: \.isNewline).compactMap { UUID(flexible: String($0)) }
            }
            add(lines("list"), hidden: false)
            add(lines("list.hidden"), hidden: true)
        } else {
            func ids(_ name: String) -> [UUID] {
                guard let d = try? Data(contentsOf: root.appendingPathComponent(name)) else { return [] }
                return stride(from: 0, to: d.count - d.count % 16, by: 16).compactMap { UUID(bytes: d.subdata(in: $0..<($0 + 16))) }
            }
            add(ids(".pi"), hidden: false)
            add(ids(".pi.hidden"), hidden: true)
        }
        return out
    }

    /// Rewrites the index files from `stories` (order = play order on the device).
    public func writeIndex() throws {
        let visible = stories.filter { !$0.hidden }, hidden = stories.filter(\.hidden)
        if isFlam {
            let lib = root.appendingPathComponent("etc/library", isDirectory: true)
            try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
            func text(_ s: [DeviceStory]) -> Data { Data(s.map { $0.uuid.uuidString.lowercased() + "\n" }.joined().utf8) }
            try write(text(visible), to: lib.appendingPathComponent("list"))
            try write(text(hidden), to: lib.appendingPathComponent("list.hidden"))
            try? FileManager.default.removeItem(at: root.appendingPathComponent("usr/0/library.cache"))
        } else {
            try write(Data(visible.flatMap { [UInt8]($0.uuid.bytes) }), to: root.appendingPathComponent(".pi"))
            try write(Data(hidden.flatMap { [UInt8]($0.uuid.bytes) }), to: root.appendingPathComponent(".pi.hidden"))
        }
    }

    /// Plain write (no atomic rename: FAT + the device firmware prefer files rewritten in place).
    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url)
    }

    // MARK: Install

    /// Checks whether `pack` can go onto this device; returns a reason if not.
    public func incompatibility(with pack: StoryPack) -> String? {
        if let b = installBlocker { return b }
        switch (device, pack.format) {
        case (.lunii, .flamPlain), (.lunii, .flamBackup), (.lunii, .luniiFlamBackup):
            return "Ce pack est au format Flam : il ne peut pas aller sur une Lunii."
        case (.lunii(let m), .luniiV3Backup) where m.model != .luniiV3:
            return "Sauvegarde de Lunii v3 : elle ne fonctionne que sur la Lunii v3 d'origine."
        case (.flam, .luniiV3Backup):
            return "Sauvegarde de Lunii v3 : elle ne fonctionne que sur la Lunii v3 d'origine."
        case (.flam(let m), .luniiPlain), (.flam(let m), .luniiEncrypted), (.flam(let m), .studio):
            return m.acceptsLuniiStories ? nil : "Cette Flam est en firmware 1.x : mets-la à jour en 2.x pour installer des histoires Lunii."
        default:
            return nil
        }
    }

    /// Installs a pack. Files are written to a temporary directory first, then moved in place,
    /// so an interrupted install never leaves a half-written story in the index.
    public func install(_ pack: StoryPack, catalog: StoryCatalog? = nil, options: InstallOptions = InstallOptions(),
                        progress: ProgressHandler? = nil) throws {
        if options.normalizeVolume, !pack.format.isDeviceBound, !pack.format.isFlamNative, !AudioConverter.canTranscode {
            throw AudioConverter.missingTranscoder
        }
        if let reason = incompatibility(with: pack) { throw StorytellerError.incompatible(reason) }
        let name = pack.displayTitle(catalog: catalog)
        if stories.contains(where: { $0.uuid == pack.uuid }) { throw StorytellerError.alreadyInstalled(name) }
        let needed = pack.estimatedSize + 1_000_000
        if needed > freeSpace { throw StorytellerError.notEnoughSpace(needed: needed, available: freeSpace) }

        let fm = FileManager.default
        try fm.createDirectory(at: contentDir, withIntermediateDirectories: true)
        let tmp = contentDir.appendingPathComponent(".tmp-\(dirName(pack.uuid))", isDirectory: true)
        try? fm.removeItem(at: tmp)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        var committed = false
        defer { if !committed { try? fm.removeItem(at: tmp) } }

        let cipher = try storyCipher(for: pack)
        var encryptedRI: Data?
        let total = pack.files.count
        for (i, file) in pack.files.enumerated() {
            try Task.checkCancellation()
            progress?(ProgressEvent(message: file.path, completed: i, total: total))
            let normalize = options.normalizeVolume && file.path.hasPrefix("sf/") && !pack.format.isDeviceBound && !pack.format.isFlamNative
            var data = try transform(file, normalize: normalize)
            if normalize, case .audio = file.transform {} else if normalize {
                data = try AudioConverter.transcode(data: data, normalize: true)
            }
            if file.encrypt, let cipher { data = cipher.encryptHeader(data) }
            if file.path == "ri" { encryptedRI = data }
            let dest = tmp.appendingPathComponent(file.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest)
        }
        try writeAuthorization(for: pack, encryptedRI: encryptedRI, into: tmp, catalog: catalog, title: name)
        try verifyStoryDirectory(tmp, format: pack.format)

        let final = contentDir.appendingPathComponent(dirName(pack.uuid), isDirectory: true)
        try? fm.removeItem(at: final) // leftover of a lost story with the same id
        try? fm.removeItem(at: hiddenDir.appendingPathComponent(dirName(pack.uuid)))
        try fm.moveItem(at: tmp, to: final)
        committed = true

        stories.append(DeviceStory(uuid: pack.uuid, hidden: false, nightMode: supportsNightMode && pack.nightMode))
        try writeIndex()
        if !pack.format.isDeviceBound {
            catalog?.addThirdParty(uuid: pack.uuid, title: pack.title ?? StoryPack.title(fromFileName: pack.source),
                                   description: pack.description, thumbnail: pack.thumbnail)
        }
        progress?(ProgressEvent(message: "Terminé", completed: total, total: total))
    }

    /// Cipher for the first 512 bytes of Lunii-format files; nil for raw copies.
    private func storyCipher(for pack: StoryPack) throws -> LuniiCipher? {
        guard pack.files.contains(where: \.encrypt) else { return nil }
        switch device {
        case .lunii(let m):
            guard let c = m.storyCipher else { throw StorytellerError.missingKeys(installBlocker ?? "") }
            return c
        case .flam(let m):
            return m.luniiCipher
        }
    }

    private func transform(_ file: StoryPack.File, normalize: Bool = false) throws -> Data {
        switch file.transform {
        case .none:
            return try file.payload.load()
        case .decryptGenericHeader:
            return LuniiCipher.generic.decryptHeader(try file.payload.load())
        case .image:
            return try ImageConverter.toLuniiBitmap(try file.payload.load())
        case .audio(let name):
            let data = try file.payload.load()
            if normalize || AudioConverter.needsTranscoding(fileName: name, data: data) {
                if case .file(let url) = file.payload { return try AudioConverter.transcode(url, normalize: normalize) }
                return try AudioConverter.transcode(data: data, normalize: normalize)
            }
            return AudioConverter.stripTags(data)
        case .flamWholeFile(let from):
            guard case .flam(let m) = device else { throw StorytellerError.incompatible("Fichier Flam sur une Lunii") }
            var data = try file.payload.load()
            if case .aes(let k, let iv)? = from { data = try FlamMetadata.decryptWhole(data, key: k, iv: iv) }
            return try FlamMetadata.encryptWhole(data, key: m.storyKey, iv: m.storyIV)
        }
    }

    private func writeAuthorization(for pack: StoryPack, encryptedRI: Data?, into dir: URL, catalog: StoryCatalog?, title: String) throws {
        if pack.format.isDeviceBound { return } // raw backup: its own bt/key is already there
        switch device {
        case .lunii(let m):
            if m.model.usesXXTEA {
                guard let ri = encryptedRI, let key = m.deviceKey else { throw StorytellerError.integrity("ri manquant") }
                try LuniiCipher.xxtea(key: key).encryptHeader(ri.prefix(0x40)).write(to: dir.appendingPathComponent("bt"))
            } else {
                guard let bt = m.bt else { throw StorytellerError.missingKeys(installBlocker ?? "") }
                try bt.write(to: dir.appendingPathComponent("bt"))
            }
        case .flam(let m):
            try m.keyFile.write(to: dir.appendingPathComponent("key"))
            if !pack.format.isFlamNative {
                let author = catalog?.info(for: pack.uuid)?.author ?? "No authors."
                let n = Self.ascii(title), a = Self.ascii(author)
                try Data("\(n)\n\(n)\n0\n\(n)\n\(a)".utf8).write(to: dir.appendingPathComponent("info"))
                if let thumb = pack.thumbnail ?? catalog?.cachedThumbnail(for: pack.uuid),
                   let liff = try? LIFF.encode(thumb) {
                    try FileManager.default.createDirectory(at: dir.appendingPathComponent("img"), withIntermediateDirectories: true)
                    try liff.write(to: dir.appendingPathComponent("img/thumbnail.lif"))
                }
            }
        }
    }

    static func ascii(_ s: String) -> String {
        s.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)?
            .unicodeScalars.filter(\.isASCII).map(String.init).joined() ?? s
    }

    /// Cipher protecting the Lunii-format story in `dir`. A v3 story may use the real device keys (from its
    /// `bt`), the keys of the `.md`, or the serial-derived keys: the one that decrypts `ri` wins.
    func storyCipher(at dir: URL) -> LuniiCipher? {
        switch device {
        case .lunii(let m) where m.model == .luniiV3:
            let bt = try? Data(contentsOf: dir.appendingPathComponent("bt"))
            let candidates = [m.v3StoryCipher(bt: bt), m.storyCipher].compactMap { $0 }
            guard let ri = try? Data(contentsOf: dir.appendingPathComponent("ri")) else { return candidates.first }
            return candidates.first { $0.decryptHeader(ri).starts(with: Data("000".utf8)) } ?? candidates.first
        case .lunii(let m): return m.storyCipher
        case .flam(let m): return m.luniiCipher
        }
    }

    // MARK: Integrity

    /// Problems found in a story directory (empty when it looks playable).
    public func problems(in dir: URL, format: StoryPack.Format? = nil) -> [String] {
        let fm = FileManager.default
        let isNative = format?.isFlamNative ?? PackReader.listFiles(dir).contains { $0.hasSuffix(".lsf") }
        if isFlam, isNative {
            return fm.fileExists(atPath: dir.appendingPathComponent("key").path) ? [] : ["fichier key manquant"]
        }
        var issues: [String] = []
        for f in ["ni", "li", "ri", "si"] where !fm.fileExists(atPath: dir.appendingPathComponent(f).path) {
            issues.append("\(f) manquant")
        }
        guard issues.isEmpty else { return issues }
        let cipher = storyCipher(at: dir)
        for (index, folder) in [("ri", "rf"), ("si", "sf")] {
            guard let raw = try? Data(contentsOf: dir.appendingPathComponent(index)), let cipher else { continue }
            let plain = cipher.decryptHeader(raw)
            guard plain.starts(with: Data("000".utf8)) else {
                issues.append("\(index) illisible avec les clés de cet appareil")
                continue
            }
            let text = String(decoding: plain.prefix { $0 != 0 }, as: UTF8.self)
            var i = text.startIndex
            while text.distance(from: i, to: text.endIndex) >= 12 {
                let entry = String(text[i..<text.index(i, offsetBy: 12)]).replacingOccurrences(of: "\\", with: "/")
                if !fm.fileExists(atPath: dir.appendingPathComponent("\(folder)/\(entry)").path) {
                    issues.append("\(folder)/\(entry) manquant")
                }
                i = text.index(i, offsetBy: 12)
            }
        }
        if case .lunii(let m) = device, m.model.usesXXTEA, let key = m.deviceKey {
            let ri = (try? Data(contentsOf: dir.appendingPathComponent("ri"))) ?? Data()
            let bt = try? Data(contentsOf: dir.appendingPathComponent("bt"))
            if bt != LuniiCipher.xxtea(key: key).encryptHeader(ri.prefix(0x40)) { issues.append("fichier d'autorisation bt invalide") }
        }
        return issues
    }

    private func verifyStoryDirectory(_ dir: URL, format: StoryPack.Format) throws {
        let issues = problems(in: dir, format: format)
        if !issues.isEmpty {
            let hint = format.isDeviceBound ? " Cette sauvegarde provient sans doute d'un autre appareil." : ""
            throw StorytellerError.integrity("Histoire invalide : \(issues.prefix(5).joined(separator: ", ")).\(hint)")
        }
    }

    /// Checks every installed story.
    public func verifyAll(progress: ProgressHandler? = nil) -> [UUID: [String]] {
        var out: [UUID: [String]] = [:]
        for (i, s) in stories.enumerated() {
            progress?(ProgressEvent(message: s.uuid.shortID, completed: i, total: stories.count))
            let dir = directory(of: s)
            let issues = FileManager.default.fileExists(atPath: dir.path) ? problems(in: dir) : ["dossier absent"]
            if !issues.isEmpty { out[s.uuid] = issues }
        }
        return out
    }

    /// Rewrites a wrong `bt` (v1/v2 only).
    public func repairAuthorization(_ story: DeviceStory) throws {
        guard case .lunii(let m) = device, m.model.usesXXTEA, let key = m.deviceKey else { return }
        let dir = directory(of: story)
        let ri = try Data(contentsOf: dir.appendingPathComponent("ri"))
        try LuniiCipher.xxtea(key: key).encryptHeader(ri.prefix(0x40)).write(to: dir.appendingPathComponent("bt"))
    }

    // MARK: Story management

    public func remove(_ uuids: [UUID], progress: ProgressHandler? = nil) throws {
        let fm = FileManager.default
        for (i, id) in uuids.enumerated() {
            progress?(ProgressEvent(message: id.shortID, completed: i, total: uuids.count))
            for base in [contentDir, hiddenDir] {
                let d = base.appendingPathComponent(dirName(id))
                if fm.fileExists(atPath: d.path) { try fm.removeItem(at: d) }
            }
            stories.removeAll { $0.uuid == id }
            try writeIndex()
        }
    }

    /// Hidden stories stay on the card but are invisible to the device and to the official app's sync.
    public func setHidden(_ uuids: [UUID], hidden: Bool) throws {
        let fm = FileManager.default
        defer { try? writeIndex() }
        for id in uuids {
            guard let i = stories.firstIndex(where: { $0.uuid == id }), stories[i].hidden != hidden else { continue }
            let from = directory(of: stories[i])
            var moved = stories[i]
            moved.hidden = hidden
            let to = directory(of: moved)
            guard fm.fileExists(atPath: from.path) else {
                throw StorytellerError.integrity("Dossier de l'histoire \(id.shortID) absent : lance « Histoires perdues » pour réparer.")
            }
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: from, to: to)
            stories[i] = moved
        }
    }

    /// Night mode availability per story (Lunii): an empty `nm` file in the story directory.
    public func setNightMode(_ uuids: [UUID], enabled: Bool) throws {
        guard supportsNightMode else { throw StorytellerError.incompatible("La Flam n'a pas de mode nuit.") }
        let fm = FileManager.default
        for id in uuids {
            guard let i = stories.firstIndex(where: { $0.uuid == id }) else { continue }
            let nm = directory(of: stories[i]).appendingPathComponent("nm")
            if enabled { if !fm.fileExists(atPath: nm.path) { try Data().write(to: nm) } } else { try? fm.removeItem(at: nm) }
            stories[i].nightMode = enabled
        }
    }

    public func saveConfig(_ newConfig: LuniiConfig) throws {
        guard !isFlam else { throw StorytellerError.incompatible("La Flam n'a pas de réglages de mode nuit.") }
        try write(newConfig.data, to: root.appendingPathComponent(".cfg"))
        config = newConfig
    }

    public enum Move: Sendable { case up, down, top, bottom }

    /// Moves the selected stories; unselected stories keep their relative order.
    public func move(_ selection: Set<UUID>, _ move: Move) throws {
        stories = Self.reordered(stories, selection: selection, move: move)
        try writeIndex()
    }

    public func reorder(_ newOrder: [UUID]) throws {
        let byID = Dictionary(uniqueKeysWithValues: stories.map { ($0.uuid, $0) })
        var out = newOrder.compactMap { byID[$0] }
        out += stories.filter { !newOrder.contains($0.uuid) }
        stories = out
        try writeIndex()
    }

    static func reordered(_ list: [DeviceStory], selection: Set<UUID>, move: Move) -> [DeviceStory] {
        switch move {
        case .top:
            return list.filter { selection.contains($0.uuid) } + list.filter { !selection.contains($0.uuid) }
        case .bottom:
            return list.filter { !selection.contains($0.uuid) } + list.filter { selection.contains($0.uuid) }
        case .up:
            var out = list
            for i in out.indices.dropFirst() where selection.contains(out[i].uuid) && !selection.contains(out[i - 1].uuid) {
                out.swapAt(i, i - 1)
            }
            return out
        case .down:
            var out = list
            for i in out.indices.dropLast().reversed() where selection.contains(out[i].uuid) && !selection.contains(out[i + 1].uuid) {
                out.swapAt(i, i + 1)
            }
            return out
        }
    }

    public func size(of story: DeviceStory) -> Int64 {
        Self.directorySize(directory(of: story))
    }

    static func directorySize(_ dir: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    // MARK: Lost stories

    public struct LostStory: Sendable, Identifiable {
        public var uuid: UUID
        public var hidden: Bool
        public var directory: URL
        public var size: Int64
        public var problems: [String]
        public var id: URL { directory }
    }

    /// Story directories present on the card but missing from the index (or unreadable leftovers).
    public func lostStories(catalog: StoryCatalog?) -> [LostStory] {
        let fm = FileManager.default
        let known = Set(stories.map { dirName($0.uuid).uppercased() })
        var out: [LostStory] = []
        for (base, hidden) in [(contentDir, false), (hiddenDir, true)] {
            let names = (try? fm.contentsOfDirectory(atPath: base.path)) ?? []
            for name in names.sorted() where !name.hasPrefix(".") && !known.contains(name.uppercased()) {
                let dir = base.appendingPathComponent(name, isDirectory: true)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let uuid: UUID? = isFlam ? UUID(flexible: name)
                    : (catalog?.resolve(shortID: name) ?? (name.count == 8 ? UUID(flexible: String(repeating: "0", count: 24) + name) : nil))
                guard let uuid else { continue }
                out.append(LostStory(uuid: uuid, hidden: hidden, directory: dir, size: Self.directorySize(dir), problems: problems(in: dir)))
            }
        }
        return out
    }

    /// Adds valid lost stories back to the index; returns how many.
    @discardableResult
    public func recover(_ lost: [LostStory]) throws -> Int {
        var n = 0
        for l in lost where l.problems.isEmpty && !stories.contains(where: { $0.uuid == l.uuid }) {
            let nm = FileManager.default.fileExists(atPath: l.directory.appendingPathComponent("nm").path)
            stories.append(DeviceStory(uuid: l.uuid, hidden: l.hidden, nightMode: !isFlam && nm))
            n += 1
        }
        try writeIndex()
        return n
    }

    /// Deletes lost story directories; returns bytes freed.
    @discardableResult
    public func deleteLost(_ lost: [LostStory]) throws -> Int64 {
        var freed: Int64 = 0
        for l in lost {
            try FileManager.default.removeItem(at: l.directory)
            freed += l.size
        }
        return freed
    }

    // MARK: Export

    public enum ExportKind: Sendable {
        /// `.plain.pk`, installable on any device.
        case plain
        /// Raw copy, only restorable on this very device.
        case deviceBackup
    }

    /// What export is allowed for a story. Official (paid) stories are never exported in a shareable form.
    public func exportKind(for story: DeviceStory, catalog: StoryCatalog) -> ExportKind? {
        let official = catalog.isOfficial(story.uuid)
        switch device {
        case .lunii(let m) where m.model.usesXXTEA:
            return official ? nil : .plain
        case .lunii, .flam:
            if official { return .deviceBackup }
            return problems(in: directory(of: story)).isEmpty ? .plain : .deviceBackup
        }
    }

    /// Exports a story to `folder`; returns the archive written.
    public func export(_ story: DeviceStory, to folder: URL, catalog: StoryCatalog, progress: ProgressHandler? = nil) throws -> URL {
        guard catalog.hasOfficialCatalog else {
            throw StorytellerError.exportForbidden("Mets d'abord à jour le catalogue officiel : il sert à reconnaître les histoires officielles, qui ne peuvent pas être exportées.")
        }
        guard let kind = exportKind(for: story, catalog: catalog) else {
            throw StorytellerError.exportForbidden("Les histoires officielles Lunii ne peuvent pas être exportées.")
        }
        let info = catalog.info(for: story.uuid)
        let title = Self.safeFileName(info?.title ?? "histoire")
        let dir = directory(of: story)
        let fm = FileManager.default
        let files = PackReader.listFiles(dir)
        let staging = fm.temporaryDirectory.appendingPathComponent("lunii-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        switch kind {
        case .deviceBackup:
            let out = folder.appendingPathComponent("\(serial).\(title).\(story.uuid.shortID).zip")
            let arcRoot = story.uuid.uuidString.lowercased()
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.copyItem(at: dir, to: staging.appendingPathComponent(arcRoot))
            try Archive.createZip(at: out, from: staging, entries: [arcRoot])
            return out
        case .plain:
            let out = folder.appendingPathComponent("\(title).\(story.uuid.shortID).plain.pk")
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            var entries: [String] = []
            let cipher = storyCipher(at: dir)
            let flamNative = files.contains { $0.hasSuffix(".lsf") }
            for (i, rel) in files.enumerated() {
                try Task.checkCancellation()
                progress?(ProgressEvent(message: rel, completed: i, total: files.count))
                var data = try Data(contentsOf: dir.appendingPathComponent(rel))
                var name = rel
                if ["bt", "key", "md"].contains(rel) { continue }
                if flamNative, case .flam(let m) = device {
                    if rel.hasSuffix(".lsf") || rel == "info" {
                        data = try FlamMetadata.decryptWhole(data, key: m.storyKey, iv: m.storyIV)
                        name = rel.hasSuffix(".lsf") ? String(rel.dropLast(4)) + ".lua" : "info.plain"
                    }
                } else {
                    if rel == "info" || rel.hasPrefix("img/") { continue }
                    if rel.hasPrefix("rf/") { name += ".bmp" } else if rel.hasPrefix("sf/") { name += ".mp3" } else if ["li", "ri", "si"].contains(rel) { name += ".plain" }
                    if rel != "ni" && rel != "nm", let cipher { data = cipher.decryptHeader(data) }
                }
                let dest = staging.appendingPathComponent(name)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: dest)
                entries.append(name)
            }
            try story.uuid.bytes.write(to: staging.appendingPathComponent("uuid.bin"))
            entries.append("uuid.bin")
            if let info {
                let meta = ["uuid": story.uuid.uuidString.lowercased(), "title": info.title, "description": info.description]
                try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]).write(to: staging.appendingPathComponent("_metadata.json"))
                entries.append("_metadata.json")
            }
            if let thumb = catalog.cachedThumbnail(for: story.uuid) {
                try thumb.write(to: staging.appendingPathComponent("_thumbnail.png"))
                entries.append("_thumbnail.png")
            }
            try Archive.createZip(at: out, from: staging, entries: entries)
            progress?(ProgressEvent(message: out.lastPathComponent, completed: files.count, total: files.count))
            return out
        }
    }

    static func safeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\?%*:|\"<>")
        let cleaned = ascii(s).unicodeScalars.map { bad.contains($0) ? "_" : String($0) }.joined()
        return cleaned.trimmingCharacters(in: .whitespaces).isEmpty ? "histoire" : String(cleaned.prefix(80))
    }

    // MARK: Story content preview

    /// Decrypted content of a Lunii-format story file (images, sounds, node tables), for previews.
    public func readPlain(_ story: DeviceStory, path: String) throws -> Data {
        let dir = directory(of: story)
        let data = try Data(contentsOf: dir.appendingPathComponent(path))
        if path == "ni" || path == "nm" { return data }
        return storyCipher(at: dir)?.decryptHeader(data) ?? data
    }
}
