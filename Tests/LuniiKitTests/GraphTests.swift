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
