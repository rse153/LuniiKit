import AVFoundation
import XCTest
import ZIPFoundation
@testable import LuniiKit

/// The pure-Swift archive backend (the default on iOS) must behave like bsdtar on the same archives.
final class SwiftArchiveBackendTests: XCTestCase {
    let swift = SwiftArchiveBackend()

    private func tree(_ dir: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey])!
        for case let url as URL in e where (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == false {
            out[String(url.standardizedFileURL.path.dropFirst(dir.standardizedFileURL.path.count + 1))] = try Data(contentsOf: url)
        }
        return out
    }

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-swiftarc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: d) }
        return d
    }

    func testSameResultAsBSDTar() throws {
        // (cp850.zip is checked below: bsdtar's result for it depends on the process locale.)
        for name in ["studio.zip", "studio.7z"] {
            let url = Fixtures.url(name)
            let a = try tempDir(), b = try tempDir()
            try swift.extract(url, into: a)
            try BSDTarArchiveBackend().extract(url, into: b)
            let ta = try tree(a), tb = try tree(b)
            XCTAssertFalse(ta.isEmpty, name)
            XCTAssertEqual(ta, tb, name)
            let files = try swift.list(url).filter { !$0.hasSuffix("/") }
            XCTAssertEqual(Set(files), Set(try BSDTarArchiveBackend().list(url).filter { !$0.hasSuffix("/") }), name)
            if let json = files.first(where: { $0.hasSuffix("story.json") }) {
                XCTAssertEqual(try swift.read(url, entry: json), try BSDTarArchiveBackend().read(url, entry: json), name)
            }
        }
        // Old DOS code page names are decoded like on macOS.
        let d = try tempDir()
        try swift.extract(Fixtures.url("cp850.zip"), into: d)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: d.path), ["Histoire à tester"])
    }

    func testTarFamily() throws {
        let src = try tempDir()
        try BSDTarArchiveBackend().extract(Fixtures.url("studio.zip"), into: src)
        let expected = try tree(src)
        for (flag, ext) in [("-z", "tar.gz"), ("-J", "tar.xz"), ("-j", "tar.bz2"), ("", "tar")] {
            let out = try tempDir().appendingPathComponent("pack.\(ext)")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            p.arguments = ["-c"] + (flag.isEmpty ? [] : [flag]) + ["-f", out.path, "-C", src.path, "."]
            try p.run()
            p.waitUntilExit()
            let dest = try tempDir()
            try swift.extract(out, into: dest)
            XCTAssertEqual(try tree(dest), expected, ext)
        }
    }

    func testCreateZipReadableByBSDTar() throws {
        let src = try tempDir()
        try BSDTarArchiveBackend().extract(Fixtures.url("studio.zip"), into: src)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("dossier/vide"), withIntermediateDirectories: true)
        try Data("é".utf8).write(to: src.appendingPathComponent("dossier/accentué.txt"))
        let entries = try FileManager.default.contentsOfDirectory(atPath: src.path).sorted()
        let zip = try tempDir().appendingPathComponent("out.zip")
        try swift.createZip(at: zip, from: src, entries: entries)
        let back = try tempDir()
        try BSDTarArchiveBackend().extract(zip, into: back)
        XCTAssertEqual(try tree(back), try tree(src))
        XCTAssertTrue(FileManager.default.fileExists(atPath: back.appendingPathComponent("dossier/vide").path))
        let again = try tempDir()
        try swift.extract(zip, into: again)
        XCTAssertEqual(try tree(again), try tree(src))
    }

    func testRefusesPathTraversal() throws {
        let dir = try tempDir()
        let zipURL = dir.appendingPathComponent("evil.zip")
        let payload = Data("pwned".utf8)
        let zip = try ZIPFoundation.Archive(url: zipURL, accessMode: .create)
        try zip.addEntry(with: "ok.txt", type: .file, uncompressedSize: Int64(payload.count)) { pos, size in
            payload.subdata(in: Int(pos)..<Int(pos) + size)
        }
        try zip.addEntry(with: "../evil.txt", type: .file, uncompressedSize: Int64(payload.count)) { pos, size in
            payload.subdata(in: Int(pos)..<Int(pos) + size)
        }
        let dest = dir.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        XCTAssertThrowsError(try swift.extract(zipURL, into: dest))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("evil.txt").path))
    }

    func testUnsupportedFormats() throws {
        let dir = try tempDir()
        let rar = dir.appendingPathComponent("x.rar")
        try Data("Rar!\u{1A}\u{07}\u{00}".utf8).write(to: rar)
        XCTAssertThrowsError(try swift.list(rar)) { XCTAssertTrue($0.localizedDescription.contains("RAR")) }
        let junk = dir.appendingPathComponent("x.zip")
        try Data(repeating: 7, count: 100).write(to: junk)
        XCTAssertThrowsError(try swift.extract(junk, into: dir))
    }

    /// Whole install path with the iOS backends: STUdio pack from a 7z, with a WAV sound that must be transcoded.
    func testInstallWithPortableBackends() throws {
        let oldArchive = Archive.backend, oldAudio = AudioConverter.transcoder
        Archive.backend = SwiftArchiveBackend()
        AudioConverter.transcoder = LameTranscoder()
        defer { Archive.backend = oldArchive; AudioConverter.transcoder = oldAudio }

        let s = try Sandbox()
        // Repack the fixture with one sound replaced by a stereo 48 kHz WAV, as a zip made by the Swift backend.
        let src = try tempDir()
        try Archive.backend.extract(Fixtures.url("studio.7z"), into: src)
        let json = src.appendingPathComponent("story.json")
        var text = try String(contentsOf: json, encoding: .utf8)
        text = text.replacingOccurrences(of: "00000000.mp3", with: "00000000.wav")
        try text.write(to: json, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: src.appendingPathComponent("assets/00000000.mp3"))
        try AudioFixtures.sine(at: src.appendingPathComponent("assets/00000000.wav"), rate: 48000, channels: 2, seconds: 0.5, amplitude: 0.5)
        let zip = try tempDir().appendingPathComponent("pack.zip")
        try Archive.createZip(at: zip, from: src, entries: try FileManager.default.contentsOfDirectory(atPath: src.path))

        let dev = try s.device("v2")
        try dev.install(try PackReader.open(zip), catalog: s.catalog)
        let story = dev.stories[0]
        XCTAssertEqual(dev.problems(in: dev.directory(of: story)), [])
        for path in ["sf/000/00000000", "sf/000/00000001"] {
            let sound = try dev.readPlain(story, path: path)
            XCTAssertTrue(AudioConverter.looksLikeMP3(sound), path)
            XCTAssertEqual(AudioConverter.inspectMP3(sound), .init(sampleRate: 44100, mono: true), path)
        }
    }
}

enum AudioFixtures {
    /// Writes a 16-bit PCM WAV sine wave.
    static func sine(at url: URL, rate: Double, channels: AVAudioChannelCount, seconds: Double, amplitude: Float, frequency: Float = 440) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(rate * seconds)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buf.frameLength = frames
        for c in 0..<Int(channels) {
            for i in 0..<Int(frames) { buf.floatChannelData![c][i] = amplitude * sin(2 * .pi * frequency * Float(i) / Float(rate)) }
        }
        try file.write(from: buf)
    }

    /// Decodes audio data and returns (duration, RMS in dBFS).
    static func measure(_ data: Data, ext: String = "mp3") throws -> (Double, Float) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-measure-\(UUID().uuidString).\(ext)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        var sum = 0.0, n = 0
        try LameTranscoder.decode(file) { p, c in
            for i in 0..<c { sum += Double(p[i] * p[i]) }
            n += c
        }
        return (Double(n) / 44100, Float(10 * log10(sum / Double(max(n, 1)))))
    }
}

final class LameTranscoderTests: XCTestCase {
    let lame = LameTranscoder()

    private func tmp(_ ext: String) -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-lame-\(UUID().uuidString).\(ext)")
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    func testWavToLuniiMP3() throws {
        for (rate, channels) in [(48000.0, AVAudioChannelCount(2)), (22050, 1), (44100, 1)] {
            let wav = tmp("wav")
            try AudioFixtures.sine(at: wav, rate: rate, channels: channels, seconds: 2, amplitude: 0.3)
            let mp3 = try lame.transcode(wav, normalize: false)
            XCTAssertEqual(AudioConverter.inspectMP3(mp3), .init(sampleRate: 44100, mono: true), "\(rate)")
            XCTAssertTrue(AudioConverter.looksLikeMP3(mp3))
            XCTAssertEqual(mp3.prefix(2), Data([0xFF, 0xFB]), "MPEG-1 Layer III frame first: no ID3, no Xing tag")
            XCTAssertFalse(AudioConverter.needsTranscoding(fileName: "x.mp3", data: mp3))
            XCTAssertNotEqual(mp3.suffix(128).prefix(3), Data("TAG".utf8))
            let (duration, _) = try AudioFixtures.measure(mp3)
            XCTAssertEqual(duration, 2, accuracy: 0.1, "\(rate)")
        }
    }

    func testDataInputAndMP3Reencode() throws {
        let wav = tmp("wav")
        try AudioFixtures.sine(at: wav, rate: 44100, channels: 2, seconds: 1, amplitude: 0.3)
        let first = try lame.transcode(data: try Data(contentsOf: wav), normalize: false)
        // An MP3 in memory (no extension) goes through again.
        let second = try lame.transcode(data: first, normalize: false)
        XCTAssertEqual(AudioConverter.inspectMP3(second), .init(sampleRate: 44100, mono: true))
    }

    func testNormalizeRaisesQuietSound() throws {
        let wav = tmp("wav")
        try AudioFixtures.sine(at: wav, rate: 44100, channels: 1, seconds: 1, amplitude: 0.02)
        let (_, plain) = try AudioFixtures.measure(try lame.transcode(wav, normalize: false))
        let (_, loud) = try AudioFixtures.measure(try lame.transcode(wav, normalize: true))
        XCTAssertGreaterThan(loud, plain + 10)
        XCTAssertEqual(loud, LameTranscoder.targetRMS, accuracy: 2)
    }

    func testOggIsRefusedClearly() {
        XCTAssertThrowsError(try lame.transcode(data: Data("OggS".utf8) + Data(count: 100), normalize: false)) {
            XCTAssertTrue($0.localizedDescription.contains("OGG"))
        }
        XCTAssertThrowsError(try lame.transcode(data: Data(repeating: 1, count: 1000), normalize: false))
    }
}
