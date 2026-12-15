import Foundation

/// Transcodes any audio into Lunii's MP3 format (44.1 kHz, mono, no ID3 tags).
/// On macOS the default is `FFmpegTranscoder`, elsewhere (iOS) `LameTranscoder`; replaceable through `AudioConverter.transcoder`.
public protocol AudioTranscoder: Sendable {
    var isAvailable: Bool { get }
    /// With `normalize`, loudness is evened out (EBU R128, -16 LUFS).
    func transcode(_ input: URL, normalize: Bool) throws -> Data
    func transcode(data: Data, normalize: Bool) throws -> Data
}

extension AudioTranscoder {
    /// Default: goes through a temporary file.
    public func transcode(data: Data, normalize: Bool) throws -> Data {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-in-\(UUID().uuidString)")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try transcode(tmp, normalize: normalize)
    }
}

/// MP3 inspection, tag stripping and (through `transcoder`) transcoding to Lunii's audio format:
/// MP3, 44.1 kHz, mono, no ID3 tags.
public enum AudioConverter {
    public struct MP3Info: Equatable, Sendable {
        public var sampleRate: Int
        public var mono: Bool
    }

    public enum Failure: Error, LocalizedError {
        case ffmpegMissing
        case ffmpegFailed(String)
        case unavailable
        public var errorDescription: String? {
            switch self {
            case .unavailable: "La conversion audio n'est pas encore disponible sur iPhone."
            case .ffmpegMissing:
                "Ce pack contient des sons qui ne sont pas au format MP3 attendu. ffmpeg est introuvable (il est normalement inclus dans Lunii.app)."
            case .ffmpegFailed(let msg): "La conversion audio a échoué : \(msg)"
            }
        }
    }

    /// Size of the ID3v2 tag at the start of `data` (0 if none).
    static func id3v2Size(_ data: Data, at offset: Int = 0) -> Int {
        let s = data.startIndex + offset
        guard data.count - offset >= 10, data[s] == 0x49, data[s + 1] == 0x44, data[s + 2] == 0x33 else { return 0 }
        let size = (Int(data[s + 6]) << 21) | (Int(data[s + 7]) << 14) | (Int(data[s + 8]) << 7) | Int(data[s + 9])
        let footer = data[s + 5] & 0x10 != 0 ? 10 : 0
        return 10 + size + footer
    }

    /// Parses the first MPEG audio frame header.
    public static func inspectMP3(_ data: Data) -> MP3Info? {
        var i = 0
        while case let n = id3v2Size(data, at: i), n > 0 { i += n }
        let bytes = [UInt8](data)
        while i + 4 <= bytes.count {
            if bytes[i] == 0xFF, bytes[i + 1] & 0xE0 == 0xE0 {
                let version = (bytes[i + 1] >> 3) & 0x3 // 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5
                let layer = (bytes[i + 1] >> 1) & 0x3
                let rateIndex = Int((bytes[i + 2] >> 2) & 0x3)
                let bitrateIndex = (bytes[i + 2] >> 4) & 0xF
                if version != 1, layer != 0, rateIndex != 3, bitrateIndex != 0xF {
                    let base = [44100, 48000, 32000][rateIndex]
                    let rate = version == 3 ? base : (version == 2 ? base / 2 : base / 4)
                    return MP3Info(sampleRate: rate, mono: (bytes[i + 3] >> 6) == 3)
                }
            }
            i += 1
        }
        return nil
    }

    /// Whether the data really is MPEG audio: an MPEG frame right at the start (after ID3 tags).
    /// `inspectMP3` alone scans for a frame marker anywhere, which other formats (OGG…) can contain by chance.
    public static func looksLikeMP3(_ data: Data) -> Bool {
        var i = 0
        while case let n = id3v2Size(data, at: i), n > 0 { i += n }
        guard i + 1 < data.count else { return false }
        let b0 = data[data.startIndex + i], b1 = data[data.startIndex + i + 1]
        return b0 == 0xFF && b1 & 0xE0 == 0xE0
    }

    /// Whether an audio asset must go through ffmpeg before landing on a Lunii.
    public static func needsTranscoding(fileName: String, data: Data) -> Bool {
        guard fileName.lowercased().hasSuffix(".mp3"), looksLikeMP3(data), let info = inspectMP3(data) else { return true }
        return info.sampleRate < 44100 || !info.mono
    }

    /// ~0.25 s of silence: MPEG-1 Layer III, 32 kbit/s, 44.1 kHz, mono (zeroed frames decode to silence).
    public static let silence: Data = {
        let frame = Data([0xFF, 0xFB, 0x10, 0xC0]) + Data(count: 104 - 4)
        return Data((0..<10).flatMap { _ in frame })
    }()

    public static func stripTags(_ data: Data) -> Data {
        var out = data
        while case let n = id3v2Size(out), n > 0, n <= out.count { out = out.dropFirst(n) }
        if out.count >= 128, out.suffix(128).prefix(3) == Data("TAG".utf8) { out = out.dropLast(128) }
        return Data(out)
    }

    /// The transcoder used by `transcode`. Set it once, at launch, before any conversion.
    #if os(macOS)
    nonisolated(unsafe) public static var transcoder: any AudioTranscoder = FFmpegTranscoder()
    #else
    nonisolated(unsafe) public static var transcoder: any AudioTranscoder = LameTranscoder()
    #endif

    public static var canTranscode: Bool { transcoder.isAvailable }

    /// Error to report when a conversion is required but `canTranscode` is false.
    static var missingTranscoder: Failure {
        #if os(macOS)
        .ffmpegMissing
        #else
        .unavailable
        #endif
    }

    /// Transcodes any audio file into Lunii's MP3 format (same settings as Lunii.QT).
    /// With `normalize`, loudness is evened out (EBU R128, -16 LUFS) so every story plays at the same volume.
    public static func transcode(_ input: URL, normalize: Bool = false) throws -> Data {
        try transcoder.transcode(input, normalize: normalize)
    }

    /// Same as `transcode(_:)` for in-memory audio.
    public static func transcode(data: Data, normalize: Bool) throws -> Data {
        try transcoder.transcode(data: data, normalize: normalize)
    }

    #if os(macOS)
    public static func ffmpegURL() -> URL? { FFmpegTranscoder.ffmpegURL() }
    #endif
}

/// Placeholder for platforms without an audio transcoder yet.
public struct UnavailableAudioTranscoder: AudioTranscoder {
    public init() {}
    public var isAvailable: Bool { false }
    public func transcode(_ input: URL, normalize: Bool) throws -> Data { throw AudioConverter.Failure.unavailable }
    public func transcode(data: Data, normalize: Bool) throws -> Data { throw AudioConverter.Failure.unavailable }
}

#if os(macOS)
/// Transcoding through an ffmpeg executable.
public struct FFmpegTranscoder: AudioTranscoder {
    public init() {}

    /// The ffmpeg shipped inside Lunii.app comes first (minimal build, see scripts/build-ffmpeg.sh);
    /// then $LUNII_FFMPEG, then a system one (Homebrew…) for development builds.
    public static func ffmpegURL() -> URL? {
        let env = ProcessInfo.processInfo.environment
        var candidates: [URL] = []
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            candidates.append(exe.appendingPathComponent("ffmpeg"))                       // Lunii.app/Contents/MacOS
            candidates.append(exe.appendingPathComponent("Lunii.app/Contents/MacOS/ffmpeg")) // CLI next to the app
        }
        if let custom = env["LUNII_FFMPEG"] { candidates.insert(URL(fileURLWithPath: custom), at: 0) }
        candidates.append(URL(fileURLWithPath: "/Applications/Lunii.app/Contents/MacOS/ffmpeg"))
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        if let path = env["PATH"] { dirs += path.split(separator: ":").map(String.init) }
        candidates += dirs.map { URL(fileURLWithPath: $0).appendingPathComponent("ffmpeg") }
        return candidates.first {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && !isDir.boolValue
                && FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    public var isAvailable: Bool { Self.ffmpegURL() != nil }

    /// Output options for Lunii's MP3 format (same settings as Lunii.QT).
    static let mp3Arguments = ["-c:a", "libmp3lame", "-ar", "44100", "-ac", "1", "-q:a", "5",
                               "-map_metadata", "-1", "-map_chapters", "-1", "-write_xing", "0", "-id3v2_version", "0", "-f", "mp3"]

    /// Runs ffmpeg and returns what it printed on stderr.
    static func run(_ args: [String], allowFailure: Bool = false) throws -> String {
        guard let ffmpeg = ffmpegURL() else { throw AudioConverter.Failure.ffmpegMissing }
        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let log = String(decoding: data, as: UTF8.self)
        guard allowFailure || p.terminationStatus == 0 else {
            throw AudioConverter.Failure.ffmpegFailed(log.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").suffix(3).joined(separator: " "))
        }
        return log
    }

    public func transcode(_ input: URL, normalize: Bool) throws -> Data {
        guard let ffmpeg = Self.ffmpegURL() else { throw AudioConverter.Failure.ffmpegMissing }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process()
        p.executableURL = ffmpeg
        var args = ["-nostdin", "-loglevel", "error", "-y", "-threads", "0", "-i", input.path, "-map", "0:a"]
        if normalize { args += ["-af", "loudnorm=I=-16:TP=-1.5:LRA=11"] }
        args += Self.mp3Arguments + [out.path]
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw AudioConverter.Failure.ffmpegFailed(String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try Data(contentsOf: out)
    }
}
#endif
