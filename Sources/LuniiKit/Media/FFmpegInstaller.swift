import CryptoKit
import Foundation

/// Downloads a static ffmpeg build (ffmpeg.martin-riedl.de) into the app's support folder,
/// after checking its published SHA-256.
public enum FFmpegInstaller {
    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
    }

    static var arch: String {
        #if arch(arm64)
        "arm64"
        #else
        "amd64"
        #endif
    }

    public static var destination: URL { AppPaths.standard.root.appendingPathComponent("ffmpeg") }

    /// Installs ffmpeg; `progress` receives 0…1.
    public static func install(session: URLSession = .shared, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let latest = URL(string: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(arch)/release/ffmpeg.zip")!
        // Resolve the redirect: the checksum lives next to the real file.
        var head = URLRequest(url: latest)
        head.httpMethod = "HEAD"
        let (_, headResponse) = try await session.data(for: head)
        guard let zipURL = headResponse.url, (headResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(errorDescription: "Téléchargement de ffmpeg indisponible pour le moment.")
        }
        let (sumData, _) = try await session.data(from: zipURL.appendingPathExtension("sha256"))
        guard let expected = String(decoding: sumData, as: UTF8.self).split(whereSeparator: \.isWhitespace).first.map(String.init),
              expected.count == 64 else {
            throw Failure(errorDescription: "Empreinte SHA-256 de ffmpeg introuvable.")
        }

        let (bytes, response) = try await session.bytes(from: zipURL)
        let total = max(1, response.expectedContentLength)
        var data = Data()
        data.reserveCapacity(Int(total))
        var last = 0.0
        for try await b in bytes {
            data.append(b)
            let f = Double(data.count) / Double(total)
            if f - last > 0.01 { last = f; progress?(min(1, f)) }
        }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else { throw Failure(errorDescription: "ffmpeg téléchargé corrompu (empreinte différente).") }

        let fm = FileManager.default
        let zip = fm.temporaryDirectory.appendingPathComponent("ffmpeg-\(UUID().uuidString).zip")
        try data.write(to: zip)
        defer { try? fm.removeItem(at: zip) }
        let dir = try Archive.extract(zip)
        defer { try? fm.removeItem(at: dir) }
        guard let bin = PackReader.listFiles(dir).first(where: { ($0 as NSString).lastPathComponent == "ffmpeg" }) else {
            throw Failure(errorDescription: "Archive ffmpeg inattendue.")
        }
        AppPaths.standard.ensure(AppPaths.standard.root)
        try? fm.removeItem(at: destination)
        try fm.copyItem(at: dir.appendingPathComponent(bin), to: destination)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)

        // Check it runs.
        let p = Process()
        p.executableURL = destination
        p.arguments = ["-hide_banner", "-version"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            try? fm.removeItem(at: destination)
            throw Failure(errorDescription: "ffmpeg téléchargé mais impossible à lancer.")
        }
        progress?(1)
        return destination
    }
}
