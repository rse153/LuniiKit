import Foundation
#if os(macOS)
import IOKit
#endif

/// A storyteller seen on the USB bus, whether or not macOS managed to mount its card.
/// Lets the app tell "nothing is plugged in" apart from "it is plugged in but the card does not mount".
public struct USBStoryteller: Hashable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        case luniiV1 = "Lunii v1"
        /// The v2 and the v3 share the same ids; the `.md` tells them apart once the card is mounted.
        case luniiV2orV3 = "Lunii v2/v3"
        /// Vendor string says Lunii but the ids are new to us (a newer model, a Flam…).
        case other = "Appareil Lunii"
    }

    public var kind: Kind
    public var serial: String?
    public var product: String?
    /// IOKit location, stable while the device stays on the same port.
    public var locationID: Int

    public init(kind: Kind, serial: String? = nil, product: String? = nil, locationID: Int = 0) {
        self.kind = kind
        self.serial = serial
        self.product = product
        self.locationID = locationID
    }

    public var description: String {
        if let serial, !serial.isEmpty { return "\(kind.rawValue) (n° \(serial))" }
        return kind.rawValue
    }
}

public enum USBStorytellers {
    /// USB ids of the known devices (same table as STUdio and Lunii.QT).
    public static let knownIDs: [(vendor: Int, product: Int, kind: USBStoryteller.Kind)] = [
        (0x0c45, 0x6820, .luniiV1),
        (0x0483, 0xa341, .luniiV2orV3),  // STMicroelectronics ids, reused by the v2 and the v3
    ]

    /// Pure matching, shared by the IOKit scan and the tests.
    public static func kind(vendor: Int, product: Int, vendorName: String?) -> USBStoryteller.Kind? {
        if let known = knownIDs.first(where: { $0.vendor == vendor && $0.product == product }) { return known.kind }
        if vendorName?.range(of: "lunii", options: .caseInsensitive) != nil { return .other }
        return nil
    }

    #if os(macOS)
    /// Storytellers currently enumerated by macOS, mounted or not. Reads the IORegistry only.
    public static func attached() -> [USBStoryteller] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [USBStoryteller] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            func property<T>(_ key: String) -> T? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? T
            }
            guard let vendor: Int = property("idVendor"), let product: Int = property("idProduct"),
                  let model = Self.kind(vendor: vendor, product: product, vendorName: property("USB Vendor Name")) else { continue }
            found.append(USBStoryteller(kind: model, serial: property("USB Serial Number"), product: property("USB Product Name"),
                                        locationID: property("locationID") ?? 0))
        }
        return found.sorted { $0.locationID < $1.locationID }
    }

    /// Calls `onChange` (on `queue`) whenever a USB device appears or disappears. Keep the instance alive.
    public final class Watcher: @unchecked Sendable {
        private let port: IONotificationPortRef
        private var iterators: [io_iterator_t] = []
        private let onChange: () -> Void

        public init?(queue: DispatchQueue = .main, onChange: @escaping () -> Void) {
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
            self.port = port
            self.onChange = onChange
            IONotificationPortSetDispatchQueue(port, queue)
            let context = Unmanaged.passUnretained(self).toOpaque()
            let callback: IOServiceMatchingCallback = { context, iterator in
                Watcher.drain(iterator)
                guard let context else { return }
                Unmanaged<Watcher>.fromOpaque(context).takeUnretainedValue().onChange()
            }
            for notification in [kIOMatchedNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                // The matching dictionary is consumed by each call, so build one per notification.
                guard IOServiceAddMatchingNotification(port, notification, IOServiceMatching("IOUSBHostDevice"), callback, context, &iterator) == KERN_SUCCESS else { continue }
                Watcher.drain(iterator)  // arms the notification
                iterators.append(iterator)
            }
        }

        deinit {
            iterators.forEach { IOObjectRelease($0) }
            IONotificationPortDestroy(port)
        }

        private static func drain(_ iterator: io_iterator_t) {
            while true {
                let object = IOIteratorNext(iterator)
                if object == 0 { break }
                IOObjectRelease(object)
            }
        }
    }
    #endif
}
