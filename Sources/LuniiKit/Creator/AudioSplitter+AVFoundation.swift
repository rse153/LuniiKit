@preconcurrency import AVFoundation
import Foundation

/// The splitter without ffmpeg (iOS; also built on macOS for tests): AVFoundation reads the file,
/// LAME writes the parts.
extension AudioSplitter {
    /// Duration and chapter marks (.m4b / .m4a chapters; MP3 chapters are not read).
    public static func probeAV(_ url: URL) async throws -> Probe {
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.fileFormat.sampleRate
        let asset = AVURLAsset(url: url)
        var chapters: [Part] = []
        let locales = (try? await asset.load(.availableChapterLocales)) ?? []
        if let locale = locales.first,
           let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [.commonKeyTitle]) {
            for g in groups {
                let start = g.timeRange.start.seconds, end = g.timeRange.end.seconds
                guard start.isFinite, end.isFinite, end > start else { continue }
                let title = try? await g.items.first { $0.commonKey == .commonKeyTitle }?.load(.stringValue)
                chapters.append(Part(start: start, end: min(end, duration), title: title?.nilIfBlank))
            }
        }
        return Probe(duration: duration, chapters: chapters)
    }

    /// Silences of at least `minSilence` seconds quieter than `noise` dBFS (like ffmpeg's silencedetect).
    public static func silencesAV(_ url: URL, noise: Float = -35, minSilence: TimeInterval = 1.5) throws -> [(start: TimeInterval, end: TimeInterval)] {
        let file = try AVAudioFile(forReading: url)
        let rate = LameTranscoder.sampleRate
        let window = Int(rate / 10)
        let threshold = powf(10, noise / 10) // mean square
        var out: [(TimeInterval, TimeInterval)] = []
        var sum: Float = 0, filled = 0, position = 0
        var silentSince: Int?
        func close(at sample: Int) {
            if let s = silentSince, Double(sample - s) / rate >= minSilence { out.append((Double(s) / rate, Double(sample) / rate)) }
            silentSince = nil
        }
        try LameTranscoder.decode(file) { samples, n in
            for i in 0..<n {
                sum += samples[i] * samples[i]
                filled += 1
                if filled == window {
                    let start = position + i + 1 - window
                    if sum / Float(window) < threshold {
                        if silentSince == nil { silentSince = start }
                    } else {
                        close(at: start)
                    }
                    sum = 0
                    filled = 0
                }
            }
            position += n
        }
        close(at: position)
        return out
    }

    /// Writes one part as a Lunii MP3.
    public static func extractAV(_ url: URL, part: Part, to output: URL) throws {
        struct Done: Error {}
        let file = try AVAudioFile(forReading: url)
        file.framePosition = AVAudioFramePosition(max(0, part.start) * file.fileFormat.sampleRate)
        let wanted = Int(part.duration * LameTranscoder.sampleRate)
        let encoder = try LameEncoder()
        var out = Data(), written = 0
        do {
            try LameTranscoder.decode(file) { samples, n in
                let take = min(n, wanted - written)
                if take > 0 { out.append(try encoder.encode(samples, count: take)) }
                written += take
                if written >= wanted { throw Done() }
            }
        } catch is Done {}
        out.append(try encoder.flush())
        try (written == 0 ? AudioConverter.silence : AudioConverter.stripTags(out)).write(to: output, options: .atomic)
    }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespaces).isEmpty ? nil : self }
}
