import Foundation

/// Downloads the latest firmware of a device from Lunii's servers (needs a Luniistore account).
/// Credentials are only used for this request and never stored.
public enum Firmware {
    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
    }

    /// Anonymous device registered by Lunii.QT to query v1/v2 firmwares.
    static let v1v2DeviceID = "-NnUun90mQ56GosDyA3R"
    static let userAgent = "unirest-java/3.1.00"

    public struct Session: Sendable {
        let token: String
        var headers: [String: String] {
            ["x-auth-token": token, "authorization": "Bearer \(token)", "user-agent": Firmware.userAgent]
        }
    }

    public static func login(email: String, password: String, session: URLSession = .shared) async throws -> Session {
        var req = URLRequest(url: URL(string: "https://server-auth-prod.lunii.com/auth/signin")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["application": "luniistore_mobile", "email": email, "password": password])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = (((((obj["response"] as? [String: Any])?["tokens"] as? [String: Any])?["access_tokens"] as? [String: Any])?["user"] as? [String: Any])?["server"] as? String)
        else { throw Failure(errorDescription: "Connexion Luniistore refusée : vérifie l'e-mail et le mot de passe.") }
        return Session(token: token)
    }

    public struct Download: Sendable {
        public var fileName: String
        public var url: URL?            // v1/v2: file URL given by the server
        public var directPath: String?  // v3/Flam: endpoint returning the file
    }

    /// Firmware files available for a device.
    public static func available(for device: Storyteller, session auth: Session, session: URLSession = .shared) async throws -> [Download] {
        switch device.device {
        case .lunii(let m) where m.model.usesXXTEA:
            let (vid, pid) = m.model == .luniiV1 ? (USBID.luniiV1Fw2.vid, USBID.luniiV1Fw2.pid) : (USBID.luniiV2V3.vid, USBID.luniiV2V3.pid)
            let q = "vendor_id=\(String(format: "%04x", vid))&product_id=\(String(format: "%04x", pid))"
            let obj = try await json("https://server-user-prod.lunii.com/v2/fah/\(v1v2DeviceID)/update?\(q)", auth, session)
            guard let update = (obj["response"] as? [String: Any])?["update"] as? [String: Any] else {
                throw Failure(errorDescription: "Réponse inattendue du serveur Lunii.")
            }
            var out: [Download] = []
            for (key, prefix) in [("fa_file", "fa"), ("fu_file", "fu")] where m.model == .luniiV1 || key == "fa_file" {
                if let f = update[key] as? [String: Any], let s = f["url"] as? String, let u = URL(string: s) {
                    out.append(Download(fileName: "\(prefix).\(m.serial).bin", url: u))
                }
            }
            return out
        case .lunii(let m):
            return [Download(fileName: "fa.\(m.serial).v3.bin", directPath: "/devices/\(m.serial)/firmware?installed=3.1.2")]
        case .flam(let m):
            return [Download(fileName: "update-main.\(m.serial).enc", directPath: "/devices/\(m.serial)/firmware?installed=1.1.1-01&chipset=main"),
                    Download(fileName: "update-comm.\(m.serial).enc", directPath: "/devices/\(m.serial)/firmware?installed=1.1.1-01&chipset=comm")]
        }
    }

    /// Downloads the device's firmware files into `folder`.
    public static func download(for device: Storyteller, auth: Session, to folder: URL, session: URLSession = .shared) async throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved: [URL] = []
        for d in try await available(for: device, session: auth, session: session) {
            var req: URLRequest
            if let u = d.url {
                req = URLRequest(url: u)
            } else {
                req = URLRequest(url: URL(string: "https://server-backend-prod.lunii.com" + d.directPath!)!)
                for (k, v) in auth.headers { req.setValue(v, forHTTPHeaderField: k) }
            }
            req.timeoutInterval = 120
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
                throw Failure(errorDescription: "Firmware introuvable sur le serveur (\(d.fileName)).")
            }
            let out = folder.appendingPathComponent(d.fileName)
            try data.write(to: out, options: .atomic)
            saved.append(out)
        }
        return saved
    }

    private static func json(_ url: String, _ auth: Session, _ session: URLSession) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: url)!)
        req.timeoutInterval = 20
        for (k, v) in auth.headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(errorDescription: "Le serveur Lunii a refusé la demande.")
        }
        return obj
    }
}
