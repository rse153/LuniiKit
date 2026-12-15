import XCTest
@testable import LuniiKit

final class GraphTests: XCTestCase {
    func testSimulatorFollowsTransitions() throws {
        let pack = try PackReader.open(Fixtures.url("studio.zip"))
        let g = try pack.graph()
        XCTAssertEqual(g.nodes.count, 3)
        XCTAssertEqual(g.nodes[0].image, "rf/000/00000000")
        XCTAssertEqual(g.nodes[2].sound, "sf/000/00000002")
        XCTAssertNil(g.nodes[2].image)
        var sim = StorySimulator(graph: g)
        sim.ok()                       // title → menu [node1, node2], starting on node1
        XCTAssertEqual(sim.current, 1)
        XCTAssertTrue(sim.canScroll)
        sim.wheel(1)
        XCTAssertEqual(sim.current, 2)
        XCTAssertFalse(sim.canScroll, "node2 disables the wheel")
        XCTAssertFalse(sim.soundFinished(), "node2 has autoplay but no ok transition")
        sim.home()                     // no home transition: back to the title
        XCTAssertEqual(sim.current, 0)
        sim.ok(); sim.home()           // node1 home → a1 option 1 = node2
        XCTAssertEqual(sim.current, 2)
        XCTAssertNotNil(ImageConverter.cgImage(fromLuniiBitmap: try pack.plainData("rf/000/00000001")))

        // Same graph read back from a device.
        let s = try Sandbox()
        let dev = try s.device("v3md7")
        try dev.install(pack)
        XCTAssertEqual(Array(try dev.graph(of: dev.stories[0]).actions.prefix(3)), g.actions) // v3 pads li with zeros
    }
}

final class StudioCompatTests: XCTestCase {
    func testSquareOneFirstAndSilentSounds() throws {
        let json = """
        {"format":"v1","version":1,"title":"t","stageNodes":[
          {"uuid":"00000000-0000-4000-8000-000000000002","image":null,"audio":null,"okTransition":null,"homeTransition":null},
          {"uuid":"00000000-0000-4000-8000-000000000001","squareOne":true,"image":null,"audio":"a.mp3",
           "okTransition":{"actionNode":"x","optionIndex":-1},"homeTransition":null}],
         "actionNodes":[{"id":"x","options":["00000000-0000-4000-8000-000000000002"]}]}
        """
        let s = try StudioStory(json: Data(json.utf8))
        XCTAssertEqual(s.uuid.uuidString, "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(s.sounds, ["a.mp3", StudioStory.silence])
        XCTAssertEqual(s.li, Data([1, 0, 0, 0, 0, 0, 0, 0]))
        let g = try StoryGraph(ni: s.ni, li: s.li, ri: s.ri, si: s.si)
        XCTAssertEqual(g.nodes[1].sound, "sf/000/00000001", "the node without audio plays the silence")
        XCTAssertEqual(g.nodes[0].ok?.optionIndex, -1)
        var sim = StorySimulator(graph: g)
        sim.ok()
        XCTAssertEqual(sim.current, 1, "random choice among one option")
    }
}
