import AVFoundation
import Foundation
import LuniiKit
import Observation

/// Helpers of the story creator shared by the Mac and iPhone apps.
enum CreatorTools {
    /// Files, with folders searched recursively, in name order ("2" before "10").
    static func files(in urls: [URL]) -> [URL] {
        var out: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue {
                let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                while let f = e?.nextObject() as? URL { out.append(f) }
            } else {
                out.append(url)
            }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg", "oga", "opus", "wma", "mp4", "m4b"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "gif", "bmp", "tif", "tiff", "webp"]

    /// "03 - La souris verte.mp3" → "La souris verte".
    static func episodeTitle(_ url: URL) -> String {
        var t = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        if let r = t.range(of: #"^\s*\d+\s*[-.)_]?\s*"#, options: .regularExpression), r.upperBound < t.endIndex { t.removeSubrange(r) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// What the user typed or pasted, as a URL (feed, Apple Podcasts or radiofrance.fr page).
    static func podcastLink(_ text: String) throws -> URL {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: t.contains("://") ? t : "https://" + t), url.host != nil else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Adresse de podcast invalide."])
        }
        return url
    }

    /// Downloads to a temporary file that keeps the URL's extension.
    static func download(_ url: URL) async throws -> URL {
        let (tmp, resp) = try await URLSession.shared.download(from: url)
        if let code = (resp as? HTTPURLResponse)?.statusCode, code >= 400 {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Téléchargement refusé (\(code))."])
        }
        let ext = url.pathExtension.isEmpty ? (resp.suggestedFilename.map { ($0 as NSString).pathExtension } ?? "mp3") : url.pathExtension
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-dl-\(UUID().uuidString).\(ext)")
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

}

/// Plays a project's media or a synthesized title, one at a time.
@MainActor @Observable
final class MediaPreview {
    static let shared = MediaPreview()
    private var player: AVAudioPlayer?
    private var streamer: AVPlayer?
    private let synth = AVSpeechSynthesizer()
    private(set) var playing: String?

    func play(_ url: URL, key: String) {
        stop()
        do {
            player = try AVAudioPlayer(contentsOf: url)
            player?.play()
            playing = key
        } catch {
            playing = nil
        }
    }

    /// Plays a remote episode without downloading it.
    func stream(_ url: URL, key: String) {
        stop()
        let p = AVPlayer(url: url)
        p.play()
        streamer = p
        playing = key
    }

    func speak(_ text: String, voice: String?, key: String) {
        stop()
        let u = AVSpeechUtterance(string: text)
        u.voice = (voice ?? SpeechVoice.defaultVoice?.id).flatMap { AVSpeechSynthesisVoice(identifier: $0) }
        synth.speak(u)
        playing = key
    }

    func stop() {
        player?.stop()
        player = nil
        streamer?.pause()
        streamer = nil
        synth.stopSpeaking(at: .immediate)
        playing = nil
    }
}

/// Microphone recordings (announcements and whole episodes), as WAV.
@MainActor @Observable
final class VoiceRecorder {
    static let shared = VoiceRecorder()
    private var recorder: AVAudioRecorder?
    private(set) var recordingKey: String?
    private(set) var paused = false
    private var url: URL?

    var elapsed: TimeInterval { recorder?.currentTime ?? 0 }

    func togglePause() {
        guard let r = recorder else { return }
        if paused { r.record() } else { r.pause() }
        paused.toggle()
    }

    func start(key: String) async -> String? {
        stopDiscarding()
        #if os(iOS)
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            guard await AVAudioApplication.requestRecordPermission() else { return "Accès au micro refusé." }
        case .denied:
            return "Lunii n'a pas accès au micro : autorise-le dans Réglages › Lunii › Micro."
        default: break
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            return error.localizedDescription
        }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { return "Accès au micro refusé." }
        case .denied, .restricted:
            return "Lunii n'a pas accès au micro : autorise-le dans Réglages Système › Confidentialité et sécurité › Micro."
        default: break
        }
        #endif
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("lunii-micro-\(UUID().uuidString).wav")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        do {
            let r = try AVAudioRecorder(url: u, settings: settings)
            guard r.record() else { return "L'enregistrement n'a pas pu démarrer." }
            recorder = r
            url = u
            recordingKey = key
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Stops and returns the recording.
    func stop() -> URL? {
        recorder?.stop()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        #endif
        recorder = nil
        recordingKey = nil
        paused = false
        defer { url = nil }
        return url
    }

    func stopDiscarding() {
        if let u = stop() { try? FileManager.default.removeItem(at: u) }
    }
}

