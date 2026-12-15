import XCTest
@testable import LuniiKit

final class CreatorTests: XCTestCase {
    func testTitleCardIsAScreenImage() throws {
        let png = try StoryArt.titleCard("Les aventures de Txomin dans la montagne", subtitle: "1 / 3")
        let bmp = try ImageConverter.toLuniiBitmap(png)
        let rows = try XCTUnwrap(ImageConverter.decodeRLE4(bmp))
        XCTAssertEqual(rows.count, 240)
        XCTAssertEqual(rows[0].count, 320)
        XCTAssertTrue(rows.joined().contains(0), "black text on the card")
        XCTAssertTrue(rows.joined().contains(15), "white background")
    }

    func testSynthesizedVoice() async throws {
        guard SpeechVoice.defaultVoice != nil else { throw XCTSkip("no French voice") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try await SpeechVoice.speak("Bonjour", voice: nil, to: url)
        XCTAssertGreaterThan(try Data(contentsOf: url).count, 1000)
        if AudioConverter.canTranscode {
            XCTAssertEqual(AudioConverter.inspectMP3(try AudioConverter.transcode(url)), .init(sampleRate: 44100, mono: true))
        }
    }

    func testBuiltStoryInstallsAndPlays() async throws {
        guard AudioConverter.canTranscode, SpeechVoice.defaultVoice != nil else { throw XCTSkip("needs ffmpeg and a voice") }
        let s = try Sandbox()
        let store = StoryProjectStore(paths: s.paths)
        var p = StoryProject(title: "Mes comptines")
        let audio = s.dir.appendingPathComponent("a.mp3")
        try AudioConverter.silence.write(to: audio)
        for t in ["Une souris verte", "Frère Jacques", "Au clair de la lune"] {
            p.episodes.append(.init(title: t, audio: try store.importMedia(audio, into: p)))
        }
        try store.save(p)
        let zip = s.dir.appendingPathComponent(StoryBuilder.fileName(for: p))
        try await StoryBuilder(store: store, normalize: false).build(p, to: zip)

        let pack = try PackReader.open(zip)
        XCTAssertEqual(pack.format, .studio)
        XCTAssertEqual(pack.uuid, p.id)
        XCTAssertEqual(pack.title, "Mes comptines")
        XCTAssertNotNil(PackReader.coverImage(zip))

        // Cover, then a menu of three titles; OK plays, the end shows the next title.
        var sim = StorySimulator(graph: try pack.graph())
        XCTAssertNotNil(sim.node.image)
        sim.ok()
        XCTAssertEqual(sim.menu.count, 3)
        sim.wheel(1)
        let second = sim.current
        sim.ok()
        XCTAssertTrue(sim.node.autoplay)
        XCTAssertTrue(sim.soundFinished())
        XCTAssertEqual(sim.position, 2, "next episode after the end")
        sim.wheel(-1)
        XCTAssertEqual(sim.current, second)

        for card in ["v2", "v3md7", "flam"] {
            let dev = try s.device(card)
            try dev.install(try PackReader.open(zip), catalog: s.catalog)
            XCTAssertEqual(dev.stories.map(\.uuid), [p.id], card)
            XCTAssertEqual(dev.problems(in: dev.directory(of: dev.stories[0])), [], card)
        }
    }

    func testChoicesAndFolders() async throws {
        guard AudioConverter.canTranscode, SpeechVoice.defaultVoice != nil else { throw XCTSkip("needs ffmpeg and a voice") }
        let s = try Sandbox()
        let store = StoryProjectStore(paths: s.paths)
        var p = StoryProject(title: "Aventures")
        let audio = s.dir.appendingPathComponent("a.mp3")
        try AudioConverter.silence.write(to: audio)
        func ep(_ t: String, audio withAudio: Bool = true, _ children: [StoryProject.Episode] = []) throws -> StoryProject.Episode {
            var e = StoryProject.Episode(title: t, audio: withAudio ? try store.importMedia(audio, into: p) : nil)
            e.children = children
            return e
        }
        p.episodes = [
            try ep("Le voyage", [try ep("La forêt"), try ep("La mer", [try ep("Le bateau")])]),
            try ep("Comptines", audio: false, [try ep("A"), try ep("B")]),
        ]
        XCTAssertEqual(p.problems, [])
        let zip = s.dir.appendingPathComponent("a.zip")
        try await StoryBuilder(store: store, normalize: false).build(p, to: zip)
        let g = try PackReader.open(zip).graph()
        var sim = StorySimulator(graph: g)
        func name() -> Int { sim.current }
        sim.ok()                                   // main menu, "Le voyage"
        let voyage = name()
        XCTAssertEqual(sim.menu.count, 2)
        sim.ok()                                   // plays the story
        XCTAssertTrue(sim.soundFinished())         // then asks: forest or sea?
        XCTAssertEqual(sim.menu.count, 2)
        sim.wheel(1)
        sim.ok()                                   // the sea
        XCTAssertTrue(sim.soundFinished())         // only choice: the boat
        XCTAssertEqual(sim.menu.count, 1)
        sim.ok()
        XCTAssertTrue(sim.soundFinished())         // end of the adventure: back to the main list, next entry
        XCTAssertEqual(sim.menu.count, 2)
        XCTAssertEqual(sim.position, 1)
        sim.ok()                                   // folder: opens its list directly
        XCTAssertEqual(sim.menu.count, 2)
        XCTAssertTrue(sim.node.wheel)
        sim.home()                                 // back up to the main list, on the folder
        XCTAssertEqual(sim.position, 1)
        sim.wheel(1)
        XCTAssertEqual(name(), voyage)

        let dev = try s.device("v2")
        try dev.install(try PackReader.open(zip), catalog: s.catalog)
        XCTAssertEqual(dev.problems(in: dev.directory(of: dev.stories[0])), [])
    }

    func testOldProjectFilesStillLoad() throws {
        let json = #"{"id":"DE4D0000-0000-4000-8000-00000000C0DE","title":"x","episodes":[{"id":"DE4D0000-0000-4000-8000-00000000C0DF","title":"e","audio":"a.mp3","announcement":{"synthesized":{}}}]}"#
        let p = try JSONDecoder.backup.decode(StoryProject.self, from: Data(json.utf8))
        XCTAssertEqual(p.episodes[0].children, [])
        XCTAssertEqual(p.allEpisodes.count, 1)
    }
}
