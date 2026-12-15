import XCTest
@testable import LuniiKit

final class MetadataTests: XCTestCase {
    func testLuniiV2() throws {
        let s = try Sandbox()
        let md = try Data(contentsOf: Fixtures.url("sd/v2/.md"))
        let m = try LuniiMetadata.parse(md, keys: s.keys)
        XCTAssertEqual(m.model, .luniiV2)
        XCTAssertEqual(m.firmware, "2.22")
        XCTAssertEqual(m.serial, "23000012345678")
        let dec = XXTEA.decrypt(md.subdata(in: 0x100..<0x200), key: LuniiCipher.genericKey, rounds: 1)
        XCTAssertEqual(m.deviceKey, dec.subdata(in: 8..<16) + dec.subdata(in: 0..<8))
        XCTAssertTrue(m.canInstall)
    }

    func testLuniiV3md7() throws {
        let s = try Sandbox()
        let md = try Data(contentsOf: Fixtures.url("sd/v3md7/.md"))
        let m = try LuniiMetadata.parse(md, keys: s.keys)
        XCTAssertEqual(m.model, .luniiV3)
        XCTAssertEqual(m.firmware, "3.2.2")
        XCTAssertEqual(m.serial, "23023030303132")
        XCTAssertEqual(m.storyKey, md.subdata(in: 0x40..<0x50).reversingWords())
        XCTAssertEqual(m.storyIV, md.subdata(in: 0x50..<0x60).reversingWords())
        XCTAssertEqual(m.bt, Data("23023030303132".utf8) + Data(count: 10) + Data("23023030".utf8))
        // The .md is backed up: it holds the story keys.
        XCTAssertNotNil(s.keys.metadataBackup(serial: m.serial, version: 7))
    }

    func testLuniiV3md6() throws {
        let s = try Sandbox()
        let md = try Data(contentsOf: Fixtures.url("sd/v3md6/.md"))
        let m = try LuniiMetadata.parse(md, keys: s.keys)
        XCTAssertEqual(m.bt, md.subdata(in: 0x40..<0x60))
        XCTAssertEqual(m.storyKey, (Data("23023030303132".utf8) + Data([0, 0])).reversingWords())
        XCTAssertEqual(m.storyIV, (Data(count: 8) + Data("23023030".utf8)).reversingWords())
    }

    func testCorruptedV3RecoversFromBackup() throws {
        let s = try Sandbox()
        let md = try Data(contentsOf: Fixtures.url("sd/v3md7/.md"))
        let good = try LuniiMetadata.parse(md, keys: s.keys)
        var broken = md
        broken[0] = 9 // unknown metadata version
        let m = try LuniiMetadata.parse(broken, keys: s.keys)
        XCTAssertTrue(m.recoveredFromBackup)
        XCTAssertEqual(m.storyKey, good.storyKey)
        XCTAssertEqual(m.bt, good.bt)
    }

    func testFlam() throws {
        let mdf = try Data(contentsOf: Fixtures.url("sd/flam/.mdf"))
        let m = try FlamMetadata.parse(mdf)
        XCTAssertEqual(m.firmwareMain, "2.1.3")
        XCTAssertEqual(m.firmwareComm, "1.0.9")
        XCTAssertEqual(m.serial, "30A1B2C3D4E5F6")
        XCTAssertEqual(m.keyFile, Data("30a1b2c3d4e5f6".utf8) + Data(count: 10) + Data("30a1b2c3".utf8))
        XCTAssertEqual(m.storyKey, mdf.subdata(in: 0x4E..<0x5E))
        XCTAssertTrue(m.acceptsLuniiStories)
    }

    func testConfigRoundTrip() {
        var c = LuniiConfig()
        c.nightModeEnabled = true; c.limitVolume = true; c.storyCount = 12; c.autoplay = true
        let back = LuniiConfig(data: c.data)
        XCTAssertEqual(back, c)
        XCTAssertEqual(back.storyCount, 8)
        XCTAssertEqual(back.values[4], 30)
        XCTAssertEqual(c.data.prefix(2), Data([0, 1]))
    }
}

final class StudioTests: XCTestCase {
    func testNodeTables() throws {
        let dir = try Archive.extract(Fixtures.url("studio.zip"))
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try StudioStory(json: Data(contentsOf: dir.appendingPathComponent("story.json")))
        XCTAssertEqual(s.uuid, UUID(uuidString: "c9d3b1a2-0000-4000-8000-00000000aa01"))
        XCTAssertEqual(s.images, ["00000000.bmp", "00000001.bmp"])
        XCTAssertEqual(s.sounds, ["00000000.mp3", "00000001.mp3", "00000002.mp3"])
        XCTAssertEqual(AudioConverter.inspectMP3(AudioConverter.silence), .init(sampleRate: 44100, mono: true))
        XCTAssertEqual(String(decoding: s.ri, as: UTF8.self), "000\\00000000000\\00000001")
        XCTAssertEqual(s.li, Data([1, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0]))

        var header = Data([1, 0, 2, 0, 0, 2, 0, 0, 0x2C, 0, 0, 0, 3, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 1])
        header.append(Data(count: 512 - header.count))
        XCTAssertEqual(s.ni.prefix(512), header)
        func i32(_ v: Int32...) -> Data { var d = Data(); v.forEach { d.appendLE($0) }; return d }
        func u16(_ v: UInt16...) -> Data { var d = Data(); v.forEach { d.appendLE($0) }; return d }
        let ff = Data(repeating: 0xFF, count: 12)
        let n1 = i32(0, 0, 0, 2, 0) + ff + u16(0, 1, 0, 0, 0, 0)
        let n2 = i32(1, 1, 2, 1, 0, 0, 2, 1) + u16(1, 1, 1, 0, 0, 0)
        let n3 = i32(-1, 2) + ff + ff + u16(0, 0, 1, 1, 1, 0)
        XCTAssertEqual(s.ni.dropFirst(512), n1 + n2 + n3)
    }
}

final class InstallTests: XCTestCase {
    func install(_ pack: String, on card: String, _ s: Sandbox) throws -> (Storyteller, StoryPack) {
        let dev = try s.device(card)
        let opened = try PackReader.open(Fixtures.url(pack))
        try dev.install(opened, catalog: s.catalog)
        return (dev, opened)
    }

    func testStudioOnEveryDevice() throws {
        let s = try Sandbox()
        for card in ["v2", "v3md6", "v3md7", "flam"] {
            for pack in ["studio.zip", "studio.7z"] {
                let (dev, p) = try install(pack, on: card, s)
                XCTAssertEqual(p.format, .studio)
                XCTAssertEqual(dev.stories.map(\.uuid), [p.uuid], card)
                let story = dev.stories[0]
                XCTAssertEqual(dev.problems(in: dev.directory(of: story)), [], "\(card) \(pack)")
                XCTAssertEqual(String(decoding: try dev.readPlain(story, path: "ri").prefix(24), as: UTF8.self), "000\\00000000000\\00000001")
                let sound = try dev.readPlain(story, path: "sf/000/00000000")
                XCTAssertFalse(sound.starts(with: Data("ID3".utf8)), "tags stripped")
                XCTAssertEqual(AudioConverter.inspectMP3(sound), .init(sampleRate: 44100, mono: true))
                XCTAssertNotNil(ImageConverter.decodeRLE4(try dev.readPlain(story, path: "rf/000/00000000")))
                // Re-open from disk: the index and night mode are read back.
                let again = try Storyteller(root: dev.root, keys: s.keys)
                XCTAssertEqual(again.stories, dev.stories)
                if card == "flam" {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: dev.directory(of: story).appendingPathComponent("img/thumbnail.lif").path))
                    let list = try String(contentsOf: dev.root.appendingPathComponent("etc/library/list"), encoding: .utf8)
                    XCTAssertEqual(list, "c9d3b1a2-0000-4000-8000-00000000aa01\n")
                } else {
                    XCTAssertTrue(again.stories[0].nightMode)
                    XCTAssertEqual(try Data(contentsOf: dev.root.appendingPathComponent(".pi")), p.uuid.bytes)
                }
            }
        }
    }

    func testV2BtIsDeviceKeyedRIHeader() throws {
        let s = try Sandbox()
        let (dev, _) = try install("studio.zip", on: "v2", s)
        guard case .lunii(let m) = dev.device else { return XCTFail() }
        let dir = dev.directory(of: dev.stories[0])
        let ri = try Data(contentsOf: dir.appendingPathComponent("ri"))
        let bt = try Data(contentsOf: dir.appendingPathComponent("bt"))
        XCTAssertEqual(bt.count, ri.count < 64 ? ri.count : 64)
        XCTAssertEqual(XXTEA.decrypt(bt, key: m.deviceKey!), ri.prefix(64))
    }

    func testExportThenReinstallEverywhere() throws {
        let s = try Sandbox()
        // A minimal official catalog: export requires one to recognize official stories.
        s.paths.ensure(s.paths.root)
        try Data(#"{"x":{"uuid":"11111111-2222-3333-4444-555555555555","title":"Officielle"}}"#.utf8).write(to: s.paths.officialDB)
        let catalog = s.catalog
        let (dev, _) = try install("studio.zip", on: "v2", s)
        let out = s.dir.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let story = dev.stories[0]
        XCTAssertEqual(dev.exportKind(for: story, catalog: catalog), .plain)
        let pk = try dev.export(story, to: out, catalog: catalog)
        XCTAssertTrue(pk.lastPathComponent.hasSuffix(".plain.pk"))
        let reference = try dev.readPlain(story, path: "sf/000/00000001")

        // Encrypted v2 directory zipped by hand, as found online.
        let v2zip = out.appendingPathComponent("story.v2.zip")
        let staging = s.dir.appendingPathComponent("v2stage")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: dev.directory(of: story), to: staging.appendingPathComponent(story.uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()))
        try Archive.createZip(at: v2zip, from: staging, entries: [story.uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()])

        for (file, format) in [(pk, StoryPack.Format.luniiPlain), (v2zip, .luniiEncrypted)] {
            for card in ["v2", "v3md6", "v3md7", "flam"] {
                let d = try s.device(card)
                let opened = try PackReader.open(file)
                XCTAssertEqual(opened.format, format)
                XCTAssertEqual(opened.uuid, story.uuid)
                try d.install(opened, catalog: catalog)
                let st = d.stories[0]
                XCTAssertEqual(d.problems(in: d.directory(of: st)), [], "\(file.lastPathComponent) → \(card)")
                XCTAssertEqual(try d.readPlain(st, path: "sf/000/00000001"), reference)
                XCTAssertTrue(st.nightMode || d.isFlam)
            }
        }
    }

    func testOfficialStoriesAreNotExported() throws {
        let s = try Sandbox()
        s.paths.ensure(s.paths.root)
        try Data(#"{"x":{"uuid":"c9d3b1a2-0000-4000-8000-00000000aa01","title":"Officielle"}}"#.utf8).write(to: s.paths.officialDB)
        let (dev, _) = try install("studio.zip", on: "v2", s)
        XCTAssertNil(dev.exportKind(for: dev.stories[0], catalog: s.catalog))
        XCTAssertThrowsError(try dev.export(dev.stories[0], to: s.dir, catalog: s.catalog))
    }

    func testV3BackupOnlyRestoresOnSameDevice() throws {
        let s = try Sandbox()
        let (dev, _) = try install("studio.zip", on: "v3md7", s)
        let story = dev.stories[0]
        let staging = s.dir.appendingPathComponent("bk")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: dev.directory(of: story), to: staging.appendingPathComponent(story.uuid.uuidString.lowercased()))
        let zip = s.dir.appendingPathComponent("backup.zip")
        try Archive.createZip(at: zip, from: staging, entries: [story.uuid.uuidString.lowercased()])

        let pack = try PackReader.open(zip)
        XCTAssertEqual(pack.format, .luniiV3Backup)
        try dev.remove([story.uuid])
        try dev.install(pack)
        XCTAssertEqual(dev.stories.count, 1)
        // A different v3 (md6 has other keys) refuses it.
        let other = try s.device("v3md6")
        XCTAssertThrowsError(try other.install(pack))
        XCTAssertTrue(other.stories.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.root.appendingPathComponent(".content/\(story.uuid.shortID)").path))
    }

    func testDuplicateAndIncompatible() throws {
        let s = try Sandbox()
        let (dev, p) = try install("studio.zip", on: "v2", s)
        XCTAssertThrowsError(try dev.install(p)) { XCTAssertTrue("\($0)".contains("alreadyInstalled")) }
    }
}

final class ManagementTests: XCTestCase {
    func testHideNightModeRemoveAndLost() throws {
        let s = try Sandbox()
        let dev = try s.device("v2")
        try dev.install(try PackReader.open(Fixtures.url("studio.zip")))
        let id = dev.stories[0].uuid
        try dev.setHidden([id], hidden: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dev.root.appendingPathComponent(".content.hidden/\(id.shortID)").path))
        XCTAssertEqual(try Data(contentsOf: dev.root.appendingPathComponent(".pi.hidden")), id.bytes)
        XCTAssertEqual(try Data(contentsOf: dev.root.appendingPathComponent(".pi")), Data())
        // Night mode works on hidden stories too (a bug in the reference).
        try dev.setNightMode([id], enabled: false)
        XCTAssertFalse(try Storyteller(root: dev.root, keys: s.keys).stories[0].nightMode)
        try dev.setHidden([id], hidden: false)

        // Forget the index: the story becomes "lost", then is recovered.
        try Data().write(to: dev.root.appendingPathComponent(".pi"))
        let reopened = try Storyteller(root: dev.root, keys: s.keys)
        let catalog = s.catalog
        catalog.addThirdParty(uuid: id, title: "Test", description: nil, thumbnail: nil)
        let lost = reopened.lostStories(catalog: catalog)
        XCTAssertEqual(lost.map(\.uuid), [id])
        XCTAssertEqual(lost[0].problems, [])
        XCTAssertEqual(try reopened.recover(lost), 1)
        XCTAssertEqual(reopened.stories.map(\.uuid), [id])

        try reopened.remove([id])
        XCTAssertTrue(reopened.stories.isEmpty)
        XCTAssertTrue(reopened.lostStories(catalog: catalog).isEmpty)
    }

    func testReorder() {
        let ids = (0..<5).map { _ in UUID() }
        let list = ids.map { DeviceStory(uuid: $0, hidden: false, nightMode: false) }
        func order(_ sel: [Int], _ m: Storyteller.Move) -> [Int] {
            Storyteller.reordered(list, selection: Set(sel.map { ids[$0] }), move: m).map { s in ids.firstIndex(of: s.uuid)! }
        }
        XCTAssertEqual(order([2], .up), [0, 2, 1, 3, 4])
        XCTAssertEqual(order([0], .up), [0, 1, 2, 3, 4])
        XCTAssertEqual(order([1, 3], .up), [1, 0, 3, 2, 4])
        XCTAssertEqual(order([1, 3], .down), [0, 2, 1, 4, 3])
        XCTAssertEqual(order([2, 4], .top), [2, 4, 0, 1, 3])
        XCTAssertEqual(order([0, 2], .bottom), [1, 3, 4, 0, 2])
    }
}

final class MediaTests: XCTestCase {
    func testRLE4KeepsOrientation() throws {
        // Top half white, bottom half black, as a PNG.
        let w = 64, h = 48
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<(h / 2) { for x in 0..<w { px[y * w + x] = 255 } }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                          bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let bmp = ImageConverter.encodeRLE4(ImageConverter.grayLevels(of: img))
        XCTAssertTrue(ImageConverter.isLuniiBitmap(bmp))
        let rows = try XCTUnwrap(ImageConverter.decodeRLE4(bmp))
        XCTAssertEqual(rows.count, 240)
        XCTAssertEqual(rows[0].count, 320)
        XCTAssertEqual(rows[10][100], 15)
        XCTAssertEqual(rows[230][100], 0)
        XCTAssertEqual(try ImageConverter.toLuniiBitmap(bmp), bmp, "already converted bitmaps are kept")
    }

    func testTagStripping() {
        var tagged = Data("ID3".utf8) + Data([3, 0, 0, 0, 0, 0, 4]) + Data([1, 2, 3, 4])
        tagged += Data([0xFF, 0xFB, 0x90, 0xC4]) + Data(count: 100)
        let clean = AudioConverter.stripTags(tagged)
        XCTAssertEqual(clean.prefix(2), Data([0xFF, 0xFB]))
        XCTAssertEqual(AudioConverter.inspectMP3(clean), .init(sampleRate: 44100, mono: true))
        XCTAssertTrue(AudioConverter.needsTranscoding(fileName: "a.ogg", data: clean))
        XCTAssertFalse(AudioConverter.needsTranscoding(fileName: "a.mp3", data: clean))
    }

    func testLIFF() throws {
        let png = try Data(contentsOf: Fixtures.url("studio.zip")) // not an image
        XCTAssertThrowsError(try LIFF.encode(png))
    }
}
