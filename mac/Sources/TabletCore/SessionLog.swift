import Foundation

/// A readable line format for recorded tablet sessions, used for test fixtures and for recording
/// live input to tune against:
///
///     hello v1 2304x1440 dpi 249/249
///     pen 35099.3511 a=1 1377.0,557.8 p=0.000 tilt=0.37 ori=2.23 b=0 tool=1
///     touch 35138.3500 flags=1 0:1210.0,733.0 1:1502.0,690.0
///
/// Besides what the tablet sends, a recording from the app holds what the Mac side changed, so
/// replaying it through `TabletSession` sees the same buttons and area. Each line is one
/// `TabletSession.Event`:
///
///     display 0,0 2560x1440
///     settings {"taps":{"2":{"keyCode":6,…}},…}
///     connected
///     claimed on
///     adjusting on
public enum SessionLog {
    public static func line(_ event: TabletSession.Event) -> String {
        switch event {
        case .tablet(let message):
            return line(message)
        case .display(let r):
            return String(format: "display %.0f,%.0f %.0fx%.0f", r.minX, r.minY, r.width, r.height)
        case .settings(let settings):
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let json = (try? encoder.encode(settings)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return "settings " + json
        case .adjusting(let on):
            return "adjusting " + (on ? "on" : "off")
        case .connected(let on):
            return on ? "connected" : "disconnected"
        case .claimed(let on):
            return "claimed " + (on ? "on" : "off")
        }
    }

    public static func event<S: StringProtocol>(_ line: S) -> TabletSession.Event? {
        let line = String(line)
        if let message = parse(line) { return .tablet(message) }
        switch line.trimmingCharacters(in: .whitespaces) {
        case "connected": return .connected(true)
        case "disconnected": return .connected(false)
        default: break
        }
        let fields = line.split(separator: " ", maxSplits: 1)
        guard fields.count == 2 else { return nil }
        switch fields[0] {
        case "display":
            let numbers = fields[1].split(whereSeparator: { ",x ".contains($0) }).compactMap { Double($0) }
            guard numbers.count == 4 else { return nil }
            return .display(Rect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
        case "settings":
            return (try? JSONDecoder().decode(PadSettings.self, from: Data(fields[1].utf8))).map(TabletSession.Event.settings)
        case "adjusting":
            return .adjusting(fields[1] == "on")
        case "claimed":
            return .claimed(fields[1] == "on")
        default:
            return nil
        }
    }

    public static func line(_ message: TabletMessage) -> String {
        switch message {
        case .hello(let h):
            return "hello v\(h.version) \(Int(h.width))x\(Int(h.height)) dpi \(Int(h.xdpi.rounded()))/\(Int(h.ydpi.rounded()))"
        case .touch(let f):
            let flags = (f.watchedFromStart ? 1 : 0) | (f.canceled ? 2 : 0)
            let fingers = f.fingers.map { finger in
                let p = finger.position ?? Point(x: .nan, y: .nan)
                return String(format: "%d:%.1f,%.1f", finger.id, p.x, p.y)
            }
            return (["touch", String(format: "%.4f", f.time), "flags=\(flags)"] + fingers).joined(separator: " ")
        case .pen(let s):
            return String(format: "pen %.4f a=%d %.1f,%.1f p=%.3f tilt=%.2f ori=%.2f b=%d tool=%d",
                          s.time, Int(s.action.rawValue), s.position.x, s.position.y, s.pressure, s.tilt, s.orientation,
                          s.sideButton ? 1 : 0, s.eraser ? 2 : 1)
        }
    }

    public static func parse<S: StringProtocol>(_ line: S) -> TabletMessage? {
        let fields = String(line).split(whereSeparator: \.isWhitespace)
        guard let kind = fields.first else { return nil }
        func value(_ prefix: String) -> Double? {
            fields.first { $0.hasPrefix(prefix) }.flatMap { Double($0.dropFirst(prefix.count)) }
        }
        func pair(_ field: Substring, _ separator: Character) -> (Double, Double)? {
            let parts = field.split(separator: separator)
            guard parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]) else { return nil }
            return (a, b)
        }

        switch kind {
        case "hello":
            guard fields.count >= 5, let version = Int(fields[1].dropFirst()),
                  let size = pair(fields[2], "x"), let dpi = pair(fields[4], "/") else { return nil }
            return .hello(TabletHello(version: version, width: size.0, height: size.1, xdpi: dpi.0, ydpi: dpi.1))
        case "touch":
            guard fields.count >= 3, let time = Double(fields[1]), let flags = value("flags=").map(Int.init) else { return nil }
            var fingers: [Finger] = []
            for field in fields.dropFirst(3) {
                let parts = field.split(separator: ":")
                guard parts.count == 2, let id = Int(parts[0]), let p = pair(parts[1], ",") else { return nil }
                fingers.append(Finger(id: id, position: Point(x: p.0, y: p.1)))
            }
            return .touch(TouchFrame(time: time, fingers: fingers, watchedFromStart: flags & 1 != 0, canceled: flags & 2 != 0))
        case "pen":
            guard fields.count >= 4, let time = Double(fields[1]),
                  let action = value("a=").flatMap({ PenAction(rawValue: UInt8($0)) }),
                  let p = pair(fields[3], ",") else { return nil }
            return .pen(PenSample(time: time, action: action, position: Point(x: p.0, y: p.1),
                                  pressure: value("p=") ?? 0, tilt: value("tilt=") ?? 0, orientation: value("ori=") ?? 0,
                                  sideButton: value("b=") == 1, eraser: value("tool=") == 2))
        default:
            return nil
        }
    }
}
