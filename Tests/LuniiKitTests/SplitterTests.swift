import XCTest
@testable import LuniiKit

final class SplitterTests: XCTestCase {
    func testParseProbeWithChapters() {
        let log = """
        Input #0, mov,mp4,m4a,3gp,3g2,mj2, from 'book.m4b':
          Duration: 01:02:03.50, start: 0.000000, bitrate: 64 kb/s
          Chapter #0:0: start 0.000000, end 600.500000
            Metadata:
              title           : Chapitre 1 : Le départ
          Chapter #0:1: start 600.500000, end 3723.500000
            Metadata:
              title           : Chapitre 2
          Stream #0:0[0x1](fre): Audio: aac (LC), 44100 Hz, stereo
            Metadata:
              title           : not a chapter
        """
        let p = AudioSplitter.parseProbe(log)
        XCTAssertEqual(p.duration, 3723.5)
        XCTAssertEqual(p.chapters, [.init(start: 0, end: 600.5, title: "Chapitre 1 : Le départ"), .init(start: 600.5, end: 3723.5, title: "Chapitre 2")])
    }

    func testSilencePlans() {
        let log = """
        [silencedetect @ 0x1] silence_start: 10
        [silencedetect @ 0x1] silence_end: 12 | silence_duration: 2
        [silencedetect @ 0x1] silence_start: 300
        [silencedetect @ 0x1] silence_end: 304 | silence_duration: 4
        [silencedetect @ 0x1] silence_start: 590
        [silencedetect @ 0x1] silence_end: 592 | silence_duration: 2
        """
        let s = AudioSplitter.parseSilences(log)
        XCTAssertEqual(s.count, 3)
        // The silence at 11 s is too close to the start: no 11-second part.
        XCTAssertEqual(AudioSplitter.planAtSilences(duration: 900, silences: s).map(\.start), [0, 302, 591])
        // Every 5 min: moved to the silence at 302, then 591 (within the slack).
        let every = AudioSplitter.planEvery(300, duration: 900, silences: s)
        XCTAssertEqual(every.map(\.start), [0, 302, 591])
        XCTAssertEqual(every.last?.end, 900)
        // No silence near: hard cuts.
        XCTAssertEqual(AudioSplitter.planEvery(300, duration: 1000, silences: []).map(\.start), [0, 300, 600])
    }

    /// 16-bit mono WAV: tone, silence, tone (seconds).
    static func wav(_ segments: [(tone: Bool, seconds: Double)]) -> Data {
        let rate = 22050
        var samples = Data()
        for seg in segments {
            for i in 0..<Int(seg.seconds * Double(rate)) {
                let v = seg.tone ? Int16(sin(Double(i) * 2 * .pi * 440 / Double(rate)) * 12000) : 0
                samples.appendLE(UInt16(bitPattern: v))
            }
        }
        var d = Data("RIFF".utf8); d.appendLE(UInt32(36 + samples.count)); d += Data("WAVEfmt ".utf8)
        d.appendLE(UInt32(16)); d.appendLE(UInt16(1)); d.appendLE(UInt16(1)); d.appendLE(UInt32(rate)); d.appendLE(UInt32(rate * 2))
        d.appendLE(UInt16(2)); d.appendLE(UInt16(16)); d += Data("data".utf8); d.appendLE(UInt32(samples.count))
        return d + samples
    }

    func testSplitRealFile() throws {
        guard AudioConverter.canTranscode else { throw XCTSkip("needs ffmpeg") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("split-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("long.wav")
        try Self.wav([(true, 4), (false, 3), (true, 5)]).write(to: src)
        let probe = try AudioSplitter.probe(src)
        XCTAssertEqual(probe.duration ?? 0, 12, accuracy: 0.1)
        let silences = try AudioSplitter.silences(src)
        XCTAssertEqual(silences.count, 1)
        let plan = AudioSplitter.planAtSilences(duration: 12, silences: silences, minPart: 2)
        XCTAssertEqual(plan.count, 2)
        XCTAssertEqual(plan[0].end, 5.5, accuracy: 0.2)
        let out = dir.appendingPathComponent("p2.mp3")
        try AudioSplitter.extract(src, part: plan[1], to: out)
        let mp3 = try Data(contentsOf: out)
        XCTAssertEqual(AudioConverter.inspectMP3(mp3), .init(sampleRate: 44100, mono: true))
        XCTAssertEqual(try AudioSplitter.probe(out).duration ?? 0, 6.5, accuracy: 0.3)
    }
}

final class PodcastTests: XCTestCase {
    func testParseFeed() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel>
          <title>Histoires du soir</title>
          <description><![CDATA[Des histoires <b>pour</b> dormir]]></description>
          <image><url>https://example.org/img.jpg</url><title>ignored</title></image>
          <itunes:image href="https://example.org/big.jpg"/>
          <item>
            <title>Le loup</title>
            <guid>ep-1</guid>
            <pubDate>Mon, 01 Dec 2025 18:00:00 +0100</pubDate>
            <itunes:duration>12:30</itunes:duration>
            <enclosure url="https://example.org/1.mp3" type="audio/mpeg" length="1"/>
          </item>
          <item>
            <title>Le renard</title>
            <pubDate>Tue, 09 Dec 2025 18:00:00 +0100</pubDate>
            <enclosure url="https://example.org/2.mp3" type="audio/mpeg" length="1"/>
          </item>
          <item><title>Sans son</title></item>
        </channel>
        </rss>
        """
        let f = try PodcastFeed.parse(Data(xml.utf8))
        XCTAssertEqual(f.title, "Histoires du soir")
        XCTAssertEqual(f.description, "Des histoires <b>pour</b> dormir")
        XCTAssertEqual(f.imageURL?.absoluteString, "https://example.org/big.jpg")
        XCTAssertEqual(f.items.map(\.title), ["Le renard", "Le loup"], "newest first, items without audio dropped")
        XCTAssertEqual(f.items[1].duration, 750)
        XCTAssertEqual(f.items[1].guid, "ep-1")
        XCTAssertEqual(f.items[0].guid, "https://example.org/2.mp3")
        XCTAssertThrowsError(try PodcastFeed.parse(Data("<html></html>".utf8)))
    }
}
