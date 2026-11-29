import Foundation

/// Parses the text output of Android's `getevent -t` (numeric) or `getevent -lt` (labelled).
///
/// getevent first prints every input device it opens (`add device N: /dev/input/eventX` followed by
/// its `name:`), then one line per event. The parser remembers the device names so the touchscreen
/// and pen can be found without hardcoding device numbers, which change between boots.
public struct GeteventParser {
    public private(set) var deviceNames: [String: String] = [:]
    private var pendingDevice: String?

    public init() {}

    /// Returns the event on this line, or nil for device listings and anything unrecognised.
    public mutating func parse<S: StringProtocol>(_ rawLine: S) -> InputEvent? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

        if line.hasPrefix("add device") {
            pendingDevice = line.split(separator: " ").last.map(String.init)
            return nil
        }
        if line.hasPrefix("name:"), let path = pendingDevice {
            let parts = line.split(separator: "\"")
            if parts.count >= 2 { deviceNames[path] = String(parts[1]) }
            pendingDevice = nil
            return nil
        }

        guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
              let time = Double(line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces))
        else { return nil }

        let fields = line[line.index(after: close)...].split(whereSeparator: \.isWhitespace)
        guard fields.count >= 4,
              let type = Self.number(fields[1], labels: Self.typeLabels),
              let code = Self.number(fields[2], labels: Self.codeLabels),
              let value = Self.value(fields[3])
        else { return nil }

        return InputEvent(time: time, device: String(fields[0].dropLast(fields[0].hasSuffix(":") ? 1 : 0)),
                          type: type, code: code, value: value)
    }

    /// The touchscreen and pen device nodes, found by name among the devices seen so far.
    public var touchscreenDevice: String? {
        deviceNames.first { $0.value.localizedCaseInsensitiveContains("touchscreen") }?.key
    }
    public var penDevice: String? {
        deviceNames.first { $0.value.localizedCaseInsensitiveContains("pen") }?.key
    }

    // Labels used by `getevent -l`; only the ones this tool reads need to be here.
    private static let typeLabels: [String: UInt16] = ["EV_SYN": 0x00, "EV_KEY": 0x01, "EV_ABS": 0x03]
    private static let codeLabels: [String: UInt16] = [
        "SYN_REPORT": 0x00,
        "ABS_MT_SLOT": 0x2f, "ABS_MT_POSITION_X": 0x35, "ABS_MT_POSITION_Y": 0x36, "ABS_MT_TRACKING_ID": 0x39,
        "BTN_DIGI": 0x140, "BTN_TOOL_PEN": 0x140, "BTN_TOUCH": 0x14a,
    ]

    private static func number(_ field: Substring, labels: [String: UInt16]) -> UInt16? {
        labels[String(field)] ?? UInt16(field, radix: 16)
    }

    private static func value(_ field: Substring) -> Int32? {
        switch field {
        case "DOWN": 1
        case "UP": 0
        case "REPEAT": 2
        default: UInt32(field, radix: 16).map { Int32(bitPattern: $0) }
        }
    }
}
