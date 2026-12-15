import Foundation
@testable import LuniiKit

enum Fixtures {
    static func url(_ name: String) -> URL { Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(name) }
}

/// Fresh temporary copy of a fixture SD card plus an isolated app-support directory.
final class Sandbox {
    let dir: URL
    let paths: AppPaths
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        paths = AppPaths(root: dir.appendingPathComponent("support"))
    }
    var keys: KeyStore { KeyStore(paths: paths, legacy: nil) }
    var catalog: StoryCatalog { StoryCatalog(paths: paths, loadLegacy: false) }

    func card(_ name: String) throws -> URL {
        let dest = dir.appendingPathComponent("card-\(name)-\(UUID().uuidString.prefix(4))")
        try FileManager.default.copyItem(at: Fixtures.url("sd/\(name)"), to: dest)
        return dest
    }
    func device(_ name: String) throws -> Storyteller { try Storyteller(root: try card(name), keys: keys) }
    deinit { try? FileManager.default.removeItem(at: dir) }
}

extension Data {
    init(hexString: String) { self = Data(hex: hexString)! }
}
