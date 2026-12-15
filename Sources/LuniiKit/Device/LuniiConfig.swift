import Foundation

/// Lunii `.cfg` settings (version 0x0100: a list of `index:u16, value:u16` pairs).
public struct LuniiConfig: Sendable, Equatable {
    public var values: [UInt16] = [300, 60, 5, 0, 0, 3, 0, 1, 1, 1]

    enum Slot: Int { case idleTime = 0, lowBatteryTime = 2, nightMode = 3, volumeLimit = 4, storyCount = 5, autoplay = 7, backToDayMode = 8 }

    public init() {}

    public init(data: Data) {
        guard data.count >= 2, data.uint16LE(at: 0) == 0x100 else { return }
        var i = 2
        while i + 4 <= data.count {
            let idx = Int(data.uint16LE(at: i)), v = data.uint16LE(at: i + 2)
            if idx < 64 {
                while values.count <= idx { values.append(0) }
                values[idx] = v
            }
            i += 4
        }
    }

    public var data: Data {
        var d = Data([0x00, 0x01])
        for (i, v) in values.enumerated() { d.appendLE(UInt16(i)); d.appendLE(v) }
        return d
    }

    private subscript(_ s: Slot) -> UInt16 {
        get { values[s.rawValue] }
        set { values[s.rawValue] = newValue }
    }

    /// Seconds before the device goes to sleep.
    public var idleTime: Int { get { Int(self[.idleTime]) } set { self[.idleTime] = UInt16(clamping: newValue) } }
    public var nightModeEnabled: Bool { get { self[.nightMode] != 0 } set { self[.nightMode] = newValue ? 1 : 0 } }
    /// The official app limits volume to 30 in night mode.
    public var limitVolume: Bool { get { self[.volumeLimit] != 0 } set { self[.volumeLimit] = newValue ? 30 : 0 } }
    /// Stories played in a row in night mode (1…8).
    public var storyCount: Int { get { Int(self[.storyCount]) } set { self[.storyCount] = UInt16(min(8, max(1, newValue))) } }
    public var autoplay: Bool { get { self[.autoplay] != 0 } set { self[.autoplay] = newValue ? 1 : 0 } }
    /// Go back to day mode after shutdown.
    public var backToDayMode: Bool { get { self[.backToDayMode] != 0 } set { self[.backToDayMode] = newValue ? 1 : 0 } }
}
