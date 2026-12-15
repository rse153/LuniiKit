import Foundation

/// Cuts a long recording (audiobook, .m4b) into episodes: at its chapter marks, at its silences,
/// or every N minutes (moved to the nearest silence so a sentence is not cut in half).
public enum AudioSplitter {
    public struct Part: Equatable, Sendable {
        public var start: TimeInterval
        public var end: TimeInterval
        public var title: String?
        public init(start: TimeInterval, end: TimeInterval, title: String? = nil) {
            self.start = start
            self.end = end
            self.title = title
        }
        public var duration: TimeInterval { end - start }
    }

    /// What ffmpeg says about a file: duration and chapter marks.
    public struct Probe: Sendable {
        public var duration: TimeInterval?
        public var chapters: [Part]
    }

    // MARK: Parsing ffmpeg output (pure, tested)

    static func parseProbe(_ log: String) -> Probe {
        var duration: TimeInterval?
        var chapters: [Part] = []
        var inChapter = false
        for raw in log.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Duration:"), duration == nil {
                let v = line.dropFirst("Duration:".count).split(separator: ",")[0].trimmingCharacters(in: .whitespaces)
                duration = parseClock(v)
            } else if line.hasPrefix("Chapter #"), let r = line.range(of: #"start (\d+(\.\d+)?), end (\d+(\.\d+)?)"#, options: .regularExpression) {
                let nums = line[r].split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
                if nums.count == 2 { chapters.append(Part(start: nums[0], end: nums[1])) }
                inChapter = true
            } else if inChapter, line.hasPrefix("title"), let colon = line.firstIndex(of: ":"), !chapters.isEmpty, chapters[chapters.count - 1].title == nil {
                let t = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                chapters[chapters.count - 1].title = t.isEmpty ? nil : t
            } else if line.hasPrefix("Stream #") || line.hasPrefix("Input #") || line.hasPrefix("Output") {
                inChapter = false
            }
        }
        return Probe(duration: duration, chapters: chapters)
    }

    static func parseClock(_ s: String) -> TimeInterval? {
        let p = s.split(separator: ":").compactMap { Double($0) }
        guard p.count == 3 else { return nil }
        return p[0] * 3600 + p[1] * 60 + p[2]
    }

    /// Silences (start, end) from `silencedetect` output.
    static func parseSilences(_ log: String) -> [(start: TimeInterval, end: TimeInterval)] {
        var out: [(TimeInterval, TimeInterval)] = []
        var start: TimeInterval?
        for line in log.split(separator: "\n") {
            if let r = line.range(of: #"silence_start: -?\d+(\.\d+)?"#, options: .regularExpression) {
                start = Double(line[r].split(separator: " ").last ?? "").map { max(0, $0) }
            } else if let r = line.range(of: #"silence_end: \d+(\.\d+)?"#, options: .regularExpression),
                      let end = Double(line[r].split(separator: " ").last ?? ""), let s = start {
                out.append((s, end))
                start = nil
            }
        }
        return out
    }

    // MARK: Planning (pure, tested)

    /// Cuts at every silence, keeping parts at least `minPart` long.
    public static func planAtSilences(duration: TimeInterval, silences: [(start: TimeInterval, end: TimeInterval)],
                                      minPart: TimeInterval = 60) -> [Part] {
        var cuts: [TimeInterval] = []
        var last: TimeInterval = 0
        for s in silences {
            let mid = (s.start + s.end) / 2
            if mid - last >= minPart && duration - mid >= minPart { cuts.append(mid); last = mid }
        }
        return parts(cuts, duration: duration)
    }

    /// Cuts about every `every` seconds, each cut moved to the nearest silence within `slack`.
    public static func planEvery(_ every: TimeInterval, duration: TimeInterval,
                                 silences: [(start: TimeInterval, end: TimeInterval)], slack: TimeInterval = 90) -> [Part] {
        guard every > 0 else { return [Part(start: 0, end: duration)] }
        var cuts: [TimeInterval] = []
        var target = every
        // A last part shorter than half the length is merged into the previous one.
        while target < duration - every / 2 {
            let mids = silences.map { ($0.start + $0.end) / 2 }
            let cut = mids.filter { abs($0 - target) <= slack && $0 > (cuts.last ?? 0) + every / 4 }
                .min { abs($0 - target) < abs($1 - target) } ?? target
            cuts.append(cut)
            target = cut + every
        }
        return parts(cuts, duration: duration)
    }

    static func parts(_ cuts: [TimeInterval], duration: TimeInterval) -> [Part] {
        let bounds = [0] + cuts + [duration]
        return zip(bounds, bounds.dropFirst()).map { Part(start: $0, end: $1) }
    }

    // MARK: Running ffmpeg

    #if os(macOS)
    public static func probe(_ url: URL) throws -> Probe {
        parseProbe(try FFmpegTranscoder.run(["-hide_banner", "-nostdin", "-i", url.path], allowFailure: true))
    }

    public static func silences(_ url: URL, noise: Int = -35, minSilence: TimeInterval = 1.5) throws -> [(start: TimeInterval, end: TimeInterval)] {
        parseSilences(try FFmpegTranscoder.run(["-hide_banner", "-nostdin", "-i", url.path, "-map", "0:a", "-af",
                                                 "silencedetect=noise=\(noise)dB:d=\(minSilence)", "-c:a", "pcm_s16le", "-f", "null", "/dev/null"]))
    }

    /// Writes one part as a Lunii MP3.
    public static func extract(_ url: URL, part: Part, to output: URL) throws {
        _ = try FFmpegTranscoder.run(["-nostdin", "-loglevel", "error", "-y", "-ss", String(format: "%.3f", part.start),
                                      "-to", String(format: "%.3f", part.end), "-i", url.path, "-map", "0:a"]
                                     + FFmpegTranscoder.mp3Arguments + [output.path])
    }
    #endif
}
