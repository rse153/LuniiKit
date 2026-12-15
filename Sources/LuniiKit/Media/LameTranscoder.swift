@preconcurrency import AVFoundation
import CLame
import Foundation

/// Transcoder without ffmpeg, for iOS (available on macOS too, for tests): AVFoundation decodes
/// (MP3, AAC/M4A, WAV, AIFF, FLAC, CAF…), downmixes to mono and resamples to 44.1 kHz; LAME 3.100
/// encodes (VBR quality 5, no Xing frame, no ID3 tags: the same settings as the ffmpeg path).
///
/// `normalize` applies a simple gain (RMS aimed at about -19 dBFS, peaks kept under -1.5 dBFS)
/// rather than ffmpeg's EBU R128 loudnorm. OGG/Opus can't be decoded by AVFoundation: clear error.
public struct LameTranscoder: AudioTranscoder {
    public enum Failure: Error, LocalizedError {
        case unreadable(String)
        case unsupportedOgg
        case encoder
        public var errorDescription: String? {
            switch self {
            case .unreadable(let name): "Son illisible (\(name)) : ce format audio n'est pas pris en charge."
            case .unsupportedOgg:
                "Ce pack contient des sons OGG/Opus, que l'iPhone ne sait pas convertir. Convertis-les en MP3 sur un ordinateur (ou installe le pack depuis le Mac)."
            case .encoder: "L'encodeur MP3 n'a pas pu démarrer."
            }
        }
    }

    public init() {}

    public var isAvailable: Bool { true }

    static let sampleRate = 44100.0
    static let targetRMS: Float = -19 // dBFS
    static let peakCeiling: Float = -1.5 // dBFS

    public func transcode(data: Data, normalize: Bool) throws -> Data {
        if data.starts(with: Data("OggS".utf8)) { throw Failure.unsupportedOgg }
        // AVAudioFile relies on the extension for some formats: give the temporary file the right one.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lunii-in-\(UUID().uuidString).\(Self.guessExtension(data))")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try transcode(tmp, normalize: normalize)
    }

    public func transcode(_ input: URL, normalize: Bool) throws -> Data {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: input)
        } catch {
            let head = (try? FileHandle(forReadingFrom: input)).flatMap { h in defer { try? h.close() }; return try? h.read(upToCount: 4) }
            if head == Data("OggS".utf8) || ["ogg", "oga", "opus"].contains(input.pathExtension.lowercased()) {
                throw Failure.unsupportedOgg
            }
            throw Failure.unreadable(input.lastPathComponent)
        }

        var gain: Float = 1
        if normalize {
            var sumSquares = 0.0, count = 0, peak: Float = 0
            try Self.decode(file) { samples, n in
                for i in 0..<n {
                    let s = samples[i]
                    sumSquares += Double(s * s)
                    peak = max(peak, abs(s))
                }
                count += n
            }
            if count > 0, sumSquares > 0 {
                let rms = Float(10 * log10(sumSquares / Double(count)))
                let wanted = powf(10, (Self.targetRMS - rms) / 20)
                let ceiling = peak > 0 ? powf(10, Self.peakCeiling / 20) / peak : wanted
                gain = min(wanted, ceiling)
            }
            file.framePosition = 0
        }

        let encoder = try LameEncoder()
        var out = Data()
        var total = 0
        var scratch: [Float] = []
        try Self.decode(file) { samples, n in
            total += n
            if gain == 1 {
                out.append(try encoder.encode(samples, count: n))
            } else {
                if scratch.count < n { scratch = [Float](repeating: 0, count: n) }
                for i in 0..<n { scratch[i] = max(-1, min(1, samples[i] * gain)) }
                try scratch.withUnsafeBufferPointer { out.append(try encoder.encode($0.baseAddress!, count: n)) }
            }
        }
        out.append(try encoder.flush())
        if total == 0 { return AudioConverter.silence }
        return AudioConverter.stripTags(out)
    }

    /// Decodes `file` from its current position as mono Float32 at 44.1 kHz, chunk by chunk.
    static func decode(_ file: AVAudioFile, _ sink: (UnsafePointer<Float>, Int) throws -> Void) throws {
        let inFormat = file.processingFormat
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw Failure.unreadable(file.url.lastPathComponent)
        }
        converter.downmix = true
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        let chunk: AVAudioFrameCount = 16384
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk) else { throw Failure.unreadable(file.url.lastPathComponent) }
        let outCapacity = AVAudioFrameCount(Double(chunk) * sampleRate / inFormat.sampleRate) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else { throw Failure.unreadable(file.url.lastPathComponent) }

        final class State: @unchecked Sendable {
            var ended = false
            var error: Error?
        }
        let state = State()
        var decoded = 0
        while true {
            output.frameLength = 0
            var convError: NSError?
            let status = converter.convert(to: output, error: &convError) { _, inStatus in
                if state.ended { inStatus.pointee = .endOfStream; return nil }
                do {
                    try file.read(into: input, frameCount: chunk)
                } catch {
                    state.error = error
                    state.ended = true
                    inStatus.pointee = .endOfStream
                    return nil
                }
                if input.frameLength == 0 {
                    state.ended = true
                    inStatus.pointee = .endOfStream
                    return nil
                }
                inStatus.pointee = .haveData
                return input
            }
            if status == .error {
                throw convError ?? Failure.unreadable(file.url.lastPathComponent)
            }
            if output.frameLength > 0, let p = output.floatChannelData?[0] {
                decoded += Int(output.frameLength)
                try sink(p, Int(output.frameLength))
            }
            // A truncated file still yields what could be decoded (like ffmpeg); an unreadable one doesn't.
            if let e = state.error, decoded == 0 { throw e }
            if status == .endOfStream || (status == .inputRanDry && state.ended) { break }
        }
    }

    static func guessExtension(_ data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        func at(_ offset: Int, _ s: String) -> Bool {
            let sig = Array(s.utf8)
            return b.count >= offset + sig.count && Array(b[offset..<(offset + sig.count)]) == sig
        }
        if at(0, "RIFF") { return "wav" }
        if at(0, "fLaC") { return "flac" }
        if at(0, "FORM") { return "aiff" }
        if at(0, "caff") { return "caf" }
        if at(4, "ftyp") { return "m4a" }
        if at(0, "OggS") { return "ogg" }
        return "mp3"
    }
}

/// Thin wrapper around a LAME encoder set up for Lunii: 44.1 kHz mono, VBR quality 5, no tags.
final class LameEncoder {
    private let gf: OpaquePointer
    private var buffer: [UInt8] = []

    init() throws {
        guard let gf = lame_init() else { throw LameTranscoder.Failure.encoder }
        self.gf = gf
        lame_set_in_samplerate(gf, 44100)
        lame_set_out_samplerate(gf, 44100)
        lame_set_num_channels(gf, 1)
        lame_set_mode(gf, MONO)
        lame_set_VBR(gf, vbr_default)
        lame_set_VBR_quality(gf, 5)
        lame_set_bWriteVbrTag(gf, 0)
        lame_set_write_id3tag_automatic(gf, 0)
        guard lame_init_params(gf) >= 0 else {
            lame_close(gf)
            throw LameTranscoder.Failure.encoder
        }
    }

    deinit { lame_close(gf) }

    func encode(_ samples: UnsafePointer<Float>, count: Int) throws -> Data {
        let needed = count + count / 4 + 7200
        if buffer.count < needed { buffer = [UInt8](repeating: 0, count: needed) }
        let size = Int32(buffer.count)
        let n = buffer.withUnsafeMutableBufferPointer {
            lame_encode_buffer_ieee_float(gf, samples, samples, Int32(count), $0.baseAddress, size)
        }
        guard n >= 0 else { throw LameTranscoder.Failure.encoder }
        return Data(buffer.prefix(Int(n)))
    }

    func flush() throws -> Data {
        if buffer.count < 7200 { buffer = [UInt8](repeating: 0, count: 7200) }
        let size = Int32(buffer.count)
        let n = buffer.withUnsafeMutableBufferPointer { lame_encode_flush(gf, $0.baseAddress, size) }
        guard n >= 0 else { throw LameTranscoder.Failure.encoder }
        return Data(buffer.prefix(Int(n)))
    }
}
