import Foundation

/// A readable line format for recorded tablet sessions, used for test fixtures and for recording
/// live input to tune against:
///
///     hello v1 2304x1440 dpi 249/249
///     pen 35099.3511 a=1 1377.0,557.8 p=0.000 tilt=0.37 ori=2.23 b=0 tool=1
///     touch 35138.3500 flags=1 0:1210,733 1:1502,690
public enum SessionLog {
    public static func line(_ message: TabletMessage) -> String {
        switch message {
        case .hello(let h):
            return "hello v\(h.version) \(Int(h.width))x\(Int(h.height)) dpi \(Int(h.xdpi.rounded()))/\(Int(h.ydpi.rounded()))"
        case .touch(let f):
            let flags = (f.watchedFromStart ? 1 : 0) | (f.canceled ? 2 : 0)
            let fingers = f.fingers.map { finger in
                let p = finger.position ?? Point(x: .nan, y: .nan)
                return String(format: "%d:%.0f,%.0f", finger.id, p.x, p.y)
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
