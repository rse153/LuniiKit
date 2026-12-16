import AVFoundation
import Foundation

/// Reads titles aloud with the system voices, into an audio file.
public enum SpeechVoice {
    public struct Voice: Identifiable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var language: String
        public var quality: Int
    }

    /// Installed voices, best first, optionally for one language prefix ("fr").
    public static func voices(language: String? = nil) -> [Voice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { language == nil || $0.language.hasPrefix(language!) }
            // Siri voices can't be rendered to a file by apps; the Eloquence ones are novelty robot voices.
            .filter { !$0.identifier.contains(".siri.") && !$0.identifier.contains(".eloquence.") }
            .map { Voice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue) }
            .sorted { ($0.quality, $1.name) > ($1.quality, $0.name) }
    }

    /// Default voice: the best installed French (France) one.
    public static var defaultVoice: Voice? {
        let fr = voices(language: "fr-FR")
        let natural = ["Thomas", "Amélie", "Audrey", "Aurélie", "Marie", "Jacques"]
        return fr.first { $0.quality > 1 } ?? fr.first { natural.contains($0.name) } ?? fr.first ?? voices(language: "fr").first
    }

    /// Writes `text` spoken by `voice` into a 16-bit WAV file at `url` (a format the bundled ffmpeg reads).
    public static func speak(_ text: String, voice: String?, to url: URL) async throws {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? defaultVoice.flatMap { AVSpeechSynthesisVoice(identifier: $0.id) }
        let job = SpeechJob(url: url)
        try await job.run(utterance)
    }
}

/// Keeps the synthesizer alive while it writes, and the file it writes to.
private final class SpeechJob: @unchecked Sendable {
    let url: URL
    let synth = AVSpeechSynthesizer()
    var file: AVAudioFile?
    var error: Error?
    var done = false
    let lock = NSLock()

    init(url: URL) { self.url = url }

    func run(_ utterance: AVSpeechUtterance) async throws {
        try? FileManager.default.removeItem(at: url)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            synth.write(utterance) { [self] buffer in
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    done = true
                    file = nil // closes the file
                    if let error { cont.resume(throwing: error) } else { cont.resume() }
                    return
                }
                do {
                    if file == nil {
                        let wav: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: pcm.format.sampleRate,
                                                  AVNumberOfChannelsKey: pcm.format.channelCount, AVLinearPCMBitDepthKey: 16,
                                                  AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
                        file = try AVAudioFile(forWriting: url, settings: wav, commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try file?.write(from: pcm)
                } catch { self.error = error }
            }
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "La voix de synthèse n'a rien produit."])
        }
    }
}
