import Foundation

/// Why no storyteller is usable although something is plugged in. Built from what the system reports,
/// so the app and the CLI tell the same story. Pure: see `DiagnosisTests`.
public struct DeviceDiagnosis: Equatable, Sendable {
    public enum Action: Sendable {
        /// macOS refused to let us read the card: the user must allow "Removable volumes".
        case openPrivacySettings
        /// Scan again (the user changed a cable, closed an app…).
        case retry
    }

    public var title: String
    public var details: [String]
    public var action: Action?
    /// macOS may still be mounting the card: show patience rather than a warning.
    public var waiting: Bool

    /// Time we give macOS to mount a card after a storyteller shows up on the bus. Mounting a FAT card
    /// takes a few seconds; the first-connection authorization prompt can take longer.
    public static let mountGracePeriod: TimeInterval = 20

    /// - usb: storytellers enumerated on the USB bus
    /// - denied: removable volumes macOS refused to let us read
    /// - mounted: how many storytellers are usable (then there is nothing to diagnose)
    /// - sinceUSB: seconds since the first storyteller appeared on the bus (`.infinity` for a one-shot CLI report)
    public static func make(usb: [USBStoryteller], denied: [URL], mounted: Int, sinceUSB: TimeInterval) -> DeviceDiagnosis? {
        if mounted > 0 { return nil }
        if !denied.isEmpty {
            let what = denied.count == 1 ? "la carte « \(denied[0].lastPathComponent) »" : "\(denied.count) volumes amovibles"
            return DeviceDiagnosis(
                title: "macOS refuse à Lunii l'accès à \(what)",
                details: ["Autorise « Volumes amovibles » dans Réglages Système › Confidentialité et sécurité › Fichiers et dossiers › Lunii, puis rebranche l'appareil."],
                action: .openPrivacySettings, waiting: false)
        }
        guard !usb.isEmpty else { return nil }
        let names = usb.map(\.description).joined(separator: ", ")
        if sinceUSB < mountGracePeriod {
            return DeviceDiagnosis(title: "\(names) détectée, montage de la carte en cours…", details: [], action: nil, waiting: true)
        }
        return DeviceDiagnosis(
            title: "\(names) détectée sur le port USB, mais sa carte ne se monte pas",
            details: [
                "Essaie un autre câble USB (certains ne font que charger) et un branchement direct, sans hub.",
                "Ferme les applications qui scrutent l'USB au branchement (Spotify, Stream Deck, navigateurs Chromium…) : elles peuvent réinitialiser la Lunii pendant le montage.",
                "Si rien n'y fait, la carte mémoire répond mal : vérifie l'appareil avec le Luniistore officiel.",
            ],
            action: .retry, waiting: false)
    }
}
