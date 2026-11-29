/// One Linux input event as printed by Android's `getevent`.
public struct InputEvent: Sendable, Equatable {
    /// Kernel timestamp in seconds.
    public var time: Double
    /// Device node, e.g. `/dev/input/event5`.
    public var device: String
    public var type: UInt16
    public var code: UInt16
    public var value: Int32

    public init(time: Double, device: String, type: UInt16, code: UInt16, value: Int32) {
        self.time = time
        self.device = device
        self.type = type
        self.code = code
        self.value = value
    }
}

/// Linux input event types (`EV_*`).
public enum EventType {
    public static let syn: UInt16 = 0x00
    public static let key: UInt16 = 0x01
    public static let abs: UInt16 = 0x03
}

/// The Linux input event codes this tool cares about.
public enum EventCode {
    public static let synReport: UInt16 = 0x00

    public static let mtSlot: UInt16 = 0x2f
    public static let mtPositionX: UInt16 = 0x35
    public static let mtPositionY: UInt16 = 0x36
    public static let mtTrackingID: UInt16 = 0x39

    /// `BTN_TOOL_PEN` (printed by getevent as `BTN_DIGI`): down while the pen hovers in range of the screen.
    public static let penInRange: UInt16 = 0x140
    /// Down while anything touches the panel.
    public static let btnTouch: UInt16 = 0x14a
    /// Samsung touchscreens hold this key down while they detect a palm on the panel.
    public static let samsungPalm: UInt16 = 0x118
}
