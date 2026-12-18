import XCTest
@testable import LuniiKit

final class DiagnosisTests: XCTestCase {
    private let v2 = USBStoryteller(kind: .luniiV2orV3, serial: "385433713131")

    func testKnownUSBIds() {
        XCTAssertEqual(USBStorytellers.kind(vendor: 0x0c45, product: 0x6820, vendorName: nil), .luniiV1)
        XCTAssertEqual(USBStorytellers.kind(vendor: 0x0483, product: 0xa341, vendorName: "STMicroelectronics"), .luniiV2orV3)
        // Unknown ids but a Lunii vendor string: still worth telling the user about.
        XCTAssertEqual(USBStorytellers.kind(vendor: 0x1234, product: 0x0001, vendorName: "Lunii"), .other)
        XCTAssertNil(USBStorytellers.kind(vendor: 0x05ac, product: 0x024f, vendorName: "Apple Inc."))
    }

    func testDescriptionNamesTheSerial() {
        XCTAssertEqual(v2.description, "Lunii v2/v3 (n° 385433713131)")
        XCTAssertEqual(USBStoryteller(kind: .luniiV1).description, "Lunii v1")
    }

    func testNothingToDiagnoseWhenMountedOrAbsent() {
        XCTAssertNil(DeviceDiagnosis.make(usb: [v2], denied: [], mounted: 1, sinceUSB: 100))
        XCTAssertNil(DeviceDiagnosis.make(usb: [], denied: [], mounted: 0, sinceUSB: 0))
    }

    func testWaitsForTheMountThenExplains() throws {
        let early = try XCTUnwrap(DeviceDiagnosis.make(usb: [v2], denied: [], mounted: 0, sinceUSB: 3))
        XCTAssertTrue(early.waiting)
        XCTAssertNil(early.action)
        XCTAssertTrue(early.title.contains("385433713131"))

        let late = try XCTUnwrap(DeviceDiagnosis.make(usb: [v2], denied: [], mounted: 0, sinceUSB: DeviceDiagnosis.mountGracePeriod))
        XCTAssertFalse(late.waiting)
        XCTAssertEqual(late.action, DeviceDiagnosis.Action.retry)
        XCTAssertEqual(late.details.count, 3, "cable, other apps, unreadable card")
    }

    func testDeniedVolumeComesFirst() throws {
        let card = URL(fileURLWithPath: "/Volumes/LUNII")
        let d = try XCTUnwrap(DeviceDiagnosis.make(usb: [v2], denied: [card], mounted: 0, sinceUSB: 1))
        XCTAssertEqual(d.action, DeviceDiagnosis.Action.openPrivacySettings)
        XCTAssertFalse(d.waiting)
        XCTAssertTrue(d.title.contains("LUNII"))
    }

    func testPermissionErrorsAreRecognized() {
        XCTAssertTrue(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError).isPermissionDenied)
        XCTAssertTrue(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)).isPermissionDenied)
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
        XCTAssertTrue(wrapped.isPermissionDenied)
        XCTAssertFalse(NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError).isPermissionDenied)
    }
}
