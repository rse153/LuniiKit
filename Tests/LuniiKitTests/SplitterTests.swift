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

    /// The iPhone path (AVFoundation + LAME), same file, same expectations.
    func testSplitWithoutFFmpeg() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("split-av-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("long.wav")
        try Self.wav([(true, 4), (false, 3), (true, 5)]).write(to: src)
        let probe = try await AudioSplitter.probeAV(src)
        XCTAssertEqual(probe.duration ?? 0, 12, accuracy: 0.1)
        let silences = try AudioSplitter.silencesAV(src)
        XCTAssertEqual(silences.count, 1)
        XCTAssertEqual(silences[0].start, 4, accuracy: 0.15)
        XCTAssertEqual(silences[0].end, 7, accuracy: 0.15)
        let plan = AudioSplitter.planAtSilences(duration: 12, silences: silences, minPart: 2)
        XCTAssertEqual(plan.count, 2)
        let out = dir.appendingPathComponent("p2.mp3")
        try AudioSplitter.extractAV(src, part: plan[1], to: out)
        let mp3 = try Data(contentsOf: out)
        XCTAssertEqual(AudioConverter.inspectMP3(mp3), .init(sampleRate: 44100, mono: true))
        let partDuration = try await AudioSplitter.probeAV(out).duration ?? 0
        XCTAssertEqual(partDuration, 6.5, accuracy: 0.3)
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
        XCTAssertFalse(f.items[1].isPromo)
        func item(_ t: String, _ d: TimeInterval?) -> PodcastFeed.Item { .init(title: t, audioURL: URL(string: "https://x/a.mp3")!, guid: t, duration: d) }
        XCTAssertTrue(item("Bande-annonce : bientôt de nouveaux épisodes", 600).isPromo)
        XCTAssertTrue(item("Retrouvez tous les épisodes sur l'appli Radio France", nil).isPromo)
        XCTAssertTrue(item("Un mot", 40).isPromo)
        XCTAssertFalse(item("Malo le petit lapin", 600).isPromo)
    }
}

final class RadioFranceTests: XCTestCase {
    func testCatalogCards() {
        let html = """
        <a href="/franceinter/podcasts/bestioles" data-testid="Link" aria-label="Bestioles " class="Link">x</a>
        <a href="/francemusique/podcasts/serie-le-chat-botte" aria-label="Le chat botté">x</a>
        <a href="/franceinter/podcasts/bestioles" aria-label="Bestioles">dup</a>
        <a href="/unknown/podcasts/x" aria-label="X">ignored</a>
        <a href="/franceinter/podcasts/l-amerique" aria-label="L&#39;Amérique &amp; nous">x</a>
        """
        let shows = RadioFrance.shows(in: html)
        XCTAssertEqual(shows.map(\.title), ["Bestioles", "Le chat botté", "L'Amérique & nous"])
        XCTAssertEqual(shows.map(\.group), ["France Inter", "France Musique", "France Inter"])
        XCTAssertEqual(shows[0].link.absoluteString, "https://www.radiofrance.fr/franceinter/podcasts/bestioles")
    }

    func testSeriesDetection() throws {
        let series = """
        <script type="application/ld+json">{"@graph":[{"@type":"WebPage","mainEntity":{"@type":"PodcastSeries","name":"Tina et Mars : un podcast à écouter en ligne ","abstract":"Rome.","image":{"url":"https://img/x.jpg"}}}]}</script>
        <a href="/franceinter/podcasts/les-aventures-de-tina/le-complot-5936168">1</a>
        <a href="/franceinter/podcasts/les-aventures-de-tina/le-medicus-2978558">2</a>
        """
        let page = URL(string: "https://www.radiofrance.fr/franceinter/podcasts/serie-tina-et-mars")!
        let s = try XCTUnwrap(RadioFrance.series(in: series, page: page))
        XCTAssertEqual(s.name, "Tina et Mars")
        XCTAssertEqual(s.summary, "Rome.")
        XCTAssertEqual(s.parents.map(\.path), ["/franceinter/podcasts/les-aventures-de-tina"])
        XCTAssertEqual(s.episodes.count, 2)
        // A podcast's own page lists its own episodes: not a series.
        let own = URL(string: "https://www.radiofrance.fr/franceinter/podcasts/les-aventures-de-tina")!
        XCTAssertNil(RadioFrance.series(in: series, page: own))
    }

    func testMenuTitles() {
        let feed = PodcastFeed(title: "Tina et les boucliers de Mars", description: "", imageURL: nil, items: [], isSerial: true)
        func t(_ s: String) -> String { feed.menuTitle(.init(title: s, audioURL: URL(string: "https://x/a.mp3")!, guid: s)) }
        XCTAssertEqual(t("Tina et les boucliers de Mars 3/10 : Le complot"), "Le complot")
        XCTAssertEqual(t("Tina et les boucliers de Mars (2/10) - La colère"), "La colère")
        XCTAssertEqual(t("Un autre titre"), "Un autre titre")
        XCTAssertEqual(t("Tina et les boucliers de Mars"), "Tina et les boucliers de Mars")
        XCTAssertEqual(t("Épisode 1/3 · Le départ pour le Népal "), "Le départ pour le Népal")
        XCTAssertEqual(t("Épisode 4 : Le retour"), "Le retour")
        XCTAssertEqual(t("1001 pattes"), "1001 pattes")
    }

    func testRadioFrancePageWithoutFeed() {
        let page = URL(string: "https://www.radiofrance.fr/franceculture/podcasts/les-aventures-du-petit-nicolas")!
        let html = """
        <link rel="alternate" type="application/rss+xml" href="https://radiofrance-podcast.net/podcast09/podcast_x.xml?a=1&amp;b=2">
        <a href="/franceculture/podcasts/serie-les-aventures-du-petit-nicolas-saison-2">S2</a>
        <a href="/franceculture/podcasts/serie-les-aventures-du-petit-nicolas-saison-1">S1</a>
        <a href="/franceculture/podcasts/serie-autre-chose">x</a>
        {__typename:"Expression",type:"episode",id:"11111111-1111-1111-1111-111111111111",manifestation:{__typename:"ManifestationAudio",duration:300},startDate:1700000000,titleProps:{href:"",text:"x",title:"Fin août"},conceptId:"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"}
        {__typename:"Expression",type:"episode",id:"22222222-2222-2222-2222-222222222222",duration:280,titleProps:{href:"",title:"Épisode 2/3 · L\\"ombre\\u00a0du yéti"},conceptId:"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"}
        {__typename:"Expression",type:"episode",id:"11111111-1111-1111-1111-111111111111",titleProps:{title:"Fin août"},conceptId:"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"}
        {__typename:"Expression",type:"episode",id:"33333333-3333-3333-3333-333333333333",titleProps:{title:"Recommandé ailleurs"},conceptId:"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"}
        """
        let episodes = RadioFrance.embeddedEpisodes(in: html)
        XCTAssertEqual(episodes.map(\.title), ["Fin août", "Épisode 2/3 · L\"ombre\u{a0}du yéti"])
        XCTAssertEqual(episodes.first?.duration, 300)
        XCTAssertEqual(episodes.first?.date, Date(timeIntervalSince1970: 1700000000))
        XCTAssertEqual(RadioFrance.seasonLinks(in: html, page: page).map(\.lastPathComponent),
                       ["serie-les-aventures-du-petit-nicolas-saison-1", "serie-les-aventures-du-petit-nicolas-saison-2"])
        XCTAssertEqual(PodcastFeed.linkedFeed(in: html, base: page)?.absoluteString,
                       "https://radiofrance-podcast.net/podcast09/podcast_x.xml?a=1&b=2")
        XCTAssertEqual(RadioFrance.cleanTitle("Écouter Les Aventures du Petit Nicolas sur France Culture"), "Les Aventures du Petit Nicolas")
        XCTAssertEqual(RadioFrance.cleanTitle("Tina : un podcast à écouter en ligne"), "Tina")
    }
}
