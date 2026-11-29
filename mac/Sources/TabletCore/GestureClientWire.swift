import Foundation

/// Messages between Tablet Bridge and gesture clients, apps that take two-finger gestures as raw
/// motion: JSON objects, one per line, positions in global screen points. See "Gesture clients"
/// in docs/protocol.md.
public enum GestureClientWire {
    public static func begin(at p: Point) -> Data {
        line(["t": "begin", "x": p.x, "y": p.y])
    }

    public static func move(_ t: Transform) -> Data {
        line(["t": "move", "fx": t.from.x, "fy": t.from.y, "tx": t.to.x, "ty": t.to.y, "s": t.scale, "r": t.degrees])
    }

    public static let end = line(["t": "end"])

    /// The claim in a line from a client: true when it claims the gestures, false when it gives
    /// them back, nil for anything else.
    public static func claim(in line: Data) -> Bool? {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["t"] as? String == "claim" else { return nil }
        return message["on"] as? Bool
    }

    private static func line(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
        data.append(0x0a)
        return data
    }
}
