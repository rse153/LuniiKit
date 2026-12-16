import XCTest
@testable import LuniiKit

final class BackupTests: XCTestCase {
    func testIncrementalBackupRestoreAndTransfer() throws {
        let s = try Sandbox()
        let dev = try s.device("v2")
        try dev.install(try PackReader.open(Fixtures.url("studio.zip")))
        let id = dev.stories[0].uuid

        let b1 = try CardBackups.create(dev, paths: s.paths, keep: 2)
        XCTAssertEqual(b1.storyCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: b1.url.appendingPathComponent(".content/\(id.shortID)/ni").path))
        // Second backup: unchanged files are hard links (same inode).
        Thread.sleep(forTimeInterval: 1.1)
        let b2 = try CardBackups.create(dev, paths: s.paths, keep: 2)
        let ino = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.appendingPathComponent(".content/\(id.shortID)/ni").path)[.systemFileNumber] as? Int) }
        XCTAssertEqual(ino(b1.url), ino(b2.url))
        XCTAssertEqual(CardBackups.list(serial: dev.serial, paths: s.paths).count, 2)

        // Wipe the card's stories, then restore.
        try dev.remove([id])
        try dev.saveConfig({ var c = dev.config!; c.nightModeEnabled = true; return c }())
        try CardBackups.restore(b2, to: dev)
        XCTAssertEqual(dev.stories.map(\.uuid), [id])
        XCTAssertEqual(dev.problems(in: dev.directory(of: dev.stories[0])), [])
        XCTAssertFalse(dev.config!.nightModeEnabled)

        // Restore refuses another device; transfer reinstalls on it instead.
        let other = try s.device("v3md7")
        XCTAssertThrowsError(try CardBackups.restore(b2, to: other))
        let catalog = s.catalog
        let report = try CardBackups.transfer(b2, to: other, catalog: catalog, keys: s.keys)
        XCTAssertEqual(report.installed, [id])
        XCTAssertEqual(other.problems(in: other.directory(of: other.stories[0])), [])
        XCTAssertEqual(try other.readPlain(other.stories[0], path: "sf/000/00000001"), try dev.readPlain(dev.stories[0], path: "sf/000/00000001"))

        // keep = 2: a third backup drops the oldest.
        Thread.sleep(forTimeInterval: 1.1)
        try CardBackups.create(dev, paths: s.paths, keep: 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b1.url.path))
    }
}

final class CollectionTests: XCTestCase {
    func testApplyCollection() throws {
        let s = try Sandbox()
        let dev = try s.device("flam")
        try dev.install(try PackReader.open(Fixtures.url("studio.zip")))
        // A second story: the same pack under another UUID.
        var other = try dev.plainPack(of: dev.stories[0], catalog: nil)
        other.uuid = UUID()
        try dev.install(other)
        let (a, b) = (dev.stories[0].uuid, dev.stories[1].uuid)

        let evening = StoryCollection(name: "Le soir", stories: [b, UUID()])
        let missing = try dev.apply(evening)
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(dev.stories.map(\.uuid), [b, a])
        XCTAssertEqual(dev.stories.map(\.hidden), [false, true])
        XCTAssertEqual(dev.activeCollection(in: [evening])?.name, "Le soir")
        try dev.apply(StoryCollection(name: "Tout", stories: [a, b]))
        XCTAssertEqual(dev.stories.map(\.hidden), [false, false])

        let store = CollectionStore(paths: s.paths)
        try store.save([evening], serial: dev.serial)
        XCTAssertEqual(store.load(serial: dev.serial), [evening])
    }
}

final class LibraryTests: XCTestCase {
    func testIdentifyAndScan() throws {
        let s = try Sandbox()
        let catalog = s.catalog
        let zip = try PackReader.identify(Fixtures.url("studio.zip"), catalog: catalog)
        let sevenZ = try PackReader.identify(Fixtures.url("studio.7z"), catalog: catalog)
        XCTAssertEqual(zip, sevenZ)
        XCTAssertEqual(zip.title, "Histoire de test éàü")
        XCTAssertNotNil(catalog.cachedThumbnail(for: zip.uuid))

        let lib = PackLibrary(folder: s.dir.appendingPathComponent("Bibliothèque"), paths: s.paths)
        XCTAssertNotNil(try lib.add(Fixtures.url("studio.zip"), catalog: catalog))
        XCTAssertNil(try lib.add(Fixtures.url("studio.7z"), catalog: catalog), "same story already in the library")
        let items = lib.scan(catalog: catalog)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(lib.item(for: zip.uuid)?.identity?.title, zip.title)
        // A fresh instance reuses the cached index.
        XCTAssertEqual(PackLibrary(folder: lib.folder, paths: s.paths).items.count, 1)
    }

    /// A library shared through iCloud: the second device sees packs not downloaded yet thanks to
    /// index-lunii.json, without opening them.
    func testSharedIndexAndCloudPlaceholders() throws {
        let s = try Sandbox(), other = try Sandbox()
        let catalog = s.catalog
        let folder = s.dir.appendingPathComponent("iCloud Lunii")
        let lib = PackLibrary(folder: folder, paths: s.paths)
        let added = try XCTUnwrap(try lib.add(Fixtures.url("studio.zip"), catalog: catalog))
        lib.scan(catalog: catalog)
        let index = folder.appendingPathComponent(PackLibrary.sharedIndexName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.path))
        XCTAssertNotNil(lib.items.first?.thumbnail, "a pack unknown to the official catalog carries its cover")

        // On the other device, iCloud hasn't downloaded the pack: only ".studio.zip.icloud" is there.
        let file = folder.appendingPathComponent(added.path)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["NSURLNameKey": added.path, "NSURLFileSizeKey": added.size], format: .binary, options: 0)
        try FileManager.default.moveItem(at: file, to: s.dir.appendingPathComponent("moved.zip"))
        try plist.write(to: folder.appendingPathComponent(".\(added.path).icloud"))
        let remote = PackLibrary(folder: folder, paths: other.paths)
        XCTAssertEqual(remote.listFiles().count, 1, "\((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])")
        let items = remote.scan(catalog: other.catalog)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].path, added.path)
        XCTAssertEqual(items[0].inCloud, true)
        XCTAssertEqual(items[0].identity?.uuid, added.identity?.uuid)
        XCTAssertEqual(items[0].size, added.size)

        // Once downloaded, it's an ordinary pack again; removing it updates the shared index.
        try FileManager.default.removeItem(at: folder.appendingPathComponent(".\(added.path).icloud"))
        try FileManager.default.moveItem(at: s.dir.appendingPathComponent("moved.zip"), to: file)
        XCTAssertNil(remote.scan(catalog: other.catalog)[0].inCloud)
        XCTAssertEqual(try remote.localURL(of: remote.items[0]), file)
        try remote.remove(remote.items[0])
        XCTAssertTrue(remote.scan(catalog: other.catalog).isEmpty)
        XCTAssertEqual(PackLibrary(folder: folder, paths: other.paths).readSharedIndex().count, 0)
    }

    func testCardReport() throws {
        let s = try Sandbox()
        let dev = try s.device("v2")
        try dev.install(try PackReader.open(Fixtures.url("studio.zip")))
        var copy = try dev.plainPack(of: dev.stories[0], catalog: nil)
        copy.uuid = UUID()
        let catalog = s.catalog
        catalog.addThirdParty(uuid: dev.stories[0].uuid, title: "Même titre", description: nil, thumbnail: nil)
        catalog.addThirdParty(uuid: copy.uuid, title: "même TITRE", description: nil, thumbnail: nil)
        try dev.install(copy)
        let r = CardReport(device: dev, catalog: catalog, library: nil, backup: nil)
        XCTAssertEqual(r.entries.count, 2)
        XCTAssertEqual(r.duplicates.count, 1)
        XCTAssertEqual(r.unprotected.count, 2)
        XCTAssertGreaterThan(r.storiesSize, 0)
    }
}

final class NormalizeTests: XCTestCase {
    func testNormalizedInstallKeepsLuniiFormat() throws {
        try XCTSkipUnless(AudioConverter.canTranscode, "ffmpeg absent")
        let s = try Sandbox()
        let dev = try s.device("v2")
        try dev.install(try PackReader.open(Fixtures.url("studio.zip")), options: InstallOptions(normalizeVolume: true))
        let sound = try dev.readPlain(dev.stories[0], path: "sf/000/00000000")
        XCTAssertEqual(AudioConverter.inspectMP3(sound), .init(sampleRate: 44100, mono: true))
        XCTAssertEqual(dev.problems(in: dev.directory(of: dev.stories[0])), [])
    }
}

final class RealWorldPackTests: XCTestCase {
    /// Old Windows zips store names in a DOS code page: extraction must still work.
    func testDOSEncodedZipNames() throws {
        let dir = try Archive.extract(Fixtures.url("cp850.zip"))
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Histoire à tester"])
    }

    func testNameBasedUUIDIsStableV5() {
        let a = UUID(nameBased: "Les artistes"), b = UUID(nameBased: "Les artistes")
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, UUID(nameBased: "Les Artistes "))
        XCTAssertEqual(a.uuidString.dropFirst(14).first, "5")
        // RFC 4122 example: python uuid.uuid5(NAMESPACE_URL, "x")
        XCTAssertEqual(UUID(nameBased: "x").uuidString.lowercased(), "4cd605e7-afa2-5360-b5b9-c5e9fb5c76f4")
    }

    func testTitleFromFileName() {
        XCTAssertEqual(StoryPack.title(fromFileName: URL(fileURLWithPath: "/x/3+ Les Artistes.zip")), "Les Artistes")
        XCTAssertEqual(StoryPack.title(fromFileName: URL(fileURLWithPath: "/x/Ernest_et_Celestine_vol_2.7z")), "Ernest et Celestine vol 2")
        XCTAssertEqual(StoryPack.title(fromFileName: URL(fileURLWithPath: "/x/Mon histoire.plain.pk")), "Mon histoire")
    }

    func testStudioNonUUIDEntryAndMissingTitle() throws {
        let json = """
        {"format":"v1","version":1,"title":"MISSING_PACK_TITLE","stageNodes":[
          {"uuid":"Les artistes","squareOne":true,"image":null,"audio":"a.mp3","okTransition":null,"homeTransition":null}],
         "actionNodes":[]}
        """
        let s = try StudioStory(json: Data(json.utf8))
        XCTAssertEqual(s.uuid, UUID(nameBased: "Les artistes"))
        XCTAssertEqual(s.title, "")
    }

    func testOfficialTitleMatchIgnoresAccentsAndPunctuation() {
        XCTAssertEqual(StoryCatalog.normalizedTitle("Pat' Patrouille à la rescousse des animaux !"),
                       StoryCatalog.normalizedTitle("Pat Patrouille a la rescousse des animaux"))
    }
}

final class MediaRegressionTests: XCTestCase {
    /// OGG data can contain an MPEG frame marker by chance: it must not pass for MP3.
    func testOggIsNotMP3() {
        var ogg = Data("OggS".utf8) + Data(count: 60)
        ogg += Data([0xFF, 0xFB, 0x90, 0xC4]) + Data(count: 100)
        XCTAssertNotNil(AudioConverter.inspectMP3(ogg), "the loose scan finds a marker")
        XCTAssertFalse(AudioConverter.looksLikeMP3(ogg))
        XCTAssertTrue(AudioConverter.needsTranscoding(fileName: "a.mp3", data: ogg))
        XCTAssertTrue(AudioConverter.looksLikeMP3(AudioConverter.silence))
    }

    /// Official Lunii images use RLE4 absolute runs (and a palette declared as "0 colours").
    func testRLE4AbsoluteRuns() throws {
        // 4×2 image: bottom row via an absolute run of 4 pixels (1,2,3,4), top row via an encoded run.
        var bmp = Data("BM".utf8)
        let palette = Data((0..<16).flatMap { k -> [UInt8] in let g = UInt8(k * 17); return [g, g, g, 0] })
        let pixels = Data([0x00, 0x04, 0x12, 0x34, 0x00, 0x00,   // absolute: 4 px, 2 bytes, word-aligned
                           0x04, 0xFF,                         // encoded: 4 px of 15
                           0x00, 0x00, 0x00, 0x01])            // end of line, end of bitmap
        let offset = 14 + 40 + palette.count
        bmp.appendLE(UInt32(offset + pixels.count)); bmp.appendLE(UInt32(0)); bmp.appendLE(UInt32(offset))
        bmp.appendLE(UInt32(40)); bmp.appendLE(Int32(4)); bmp.appendLE(Int32(2)); bmp.appendLE(UInt16(1)); bmp.appendLE(UInt16(4))
        bmp.appendLE(UInt32(2)); bmp.appendLE(UInt32(pixels.count)); bmp.appendLE(UInt32(0)); bmp.appendLE(UInt32(0))
        bmp.appendLE(UInt32(0)); bmp.appendLE(UInt32(0))
        bmp += palette + pixels
        let rows = try XCTUnwrap(ImageConverter.decodeRLE4(bmp))
        XCTAssertEqual(rows, [[15, 15, 15, 15], [1, 2, 3, 4]])
        XCTAssertNotNil(ImageConverter.cgImage(fromLuniiBitmap: bmp))
    }
}
