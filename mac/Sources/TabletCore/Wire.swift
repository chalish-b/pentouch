import Foundation

/// The messages the tablet sends. See docs/protocol.md.
public enum TabletMessage: Equatable, Sendable {
    case hello(TabletHello)
    case touch(TouchFrame)
    case pen(PenSample)
}

public struct TabletHello: Equatable, Sendable {
    public var version: Int
    /// The drawing surface, in pixels.
    public var width: Double
    public var height: Double
    public var xdpi: Double
    public var ydpi: Double

    public init(version: Int = Wire.version, width: Double, height: Double, xdpi: Double, ydpi: Double) {
        self.version = version
        self.width = width
        self.height = height
        self.xdpi = xdpi
        self.ydpi = ydpi
    }
}

public enum PenAction: UInt8, Sendable {
    case hoverEnter = 0, hoverMove, hoverExit, down, move, up, cancel
}

public struct PenSample: Equatable, Sendable {
    public var time: Double
    public var action: PenAction
    public var position: Point
    /// 0–1 while touching, 0 while hovering.
    public var pressure: Double
    /// Radians from perpendicular.
    public var tilt: Double
    /// Radians, the direction the pen points, clockwise from up.
    public var orientation: Double
    public var sideButton: Bool
    public var eraser: Bool

    public init(time: Double, action: PenAction, position: Point, pressure: Double = 0, tilt: Double = 0,
                orientation: Double = 0, sideButton: Bool = false, eraser: Bool = false) {
        self.time = time
        self.action = action
        self.position = position
        self.pressure = pressure
        self.tilt = tilt
        self.orientation = orientation
        self.sideButton = sideButton
        self.eraser = eraser
    }

    /// Hovering or touching. A hover exit or a lift may be followed straight away by the tip
    /// touching down or the pen hovering again, but if nothing follows, the pen is gone.
    public var inRange: Bool { action != .hoverExit && action != .up && action != .cancel }
}

public enum Wire {
    public static let version = 1
    public static let socketName = "tabletbridge"

    static let hello: UInt8 = 1
    static let touch: UInt8 = 2
    static let pen: UInt8 = 3
    static let layout: UInt8 = 17

    /// The `layout` message: what the tablet shows, the drawing area's outline and the buttons.
    public static func layout(_ layout: PadLayout) -> Data {
        var payload = Writer()
        func rect(_ r: Rect) { for value in [r.minX, r.minY, r.maxX, r.maxY] { payload.f32(value) } }
        payload.u8(layout.adjusting ? 1 : 0)
        rect(layout.area)
        let buttons = layout.buttons.prefix(255)
        payload.u8(UInt8(buttons.count))
        for button in buttons {
            rect(button.frame)
            payload.u8((button.pressed ? 1 : 0) | (button.active ? 0 : 2))
            // Whole characters, up to 64 bytes, so the message always fits its length field.
            var title = Substring(button.title)
            while title.utf8.count > 64 { title = title.dropLast() }
            payload.u8(UInt8(title.utf8.count))
            payload.data.append(contentsOf: title.utf8)
        }
        var caption = Substring(layout.caption)
        while caption.utf8.count > 255 { caption = caption.dropLast() }
        payload.u8(UInt8(caption.utf8.count))
        payload.data.append(contentsOf: caption.utf8)
        var writer = Writer()
        writer.u8(Self.layout)
        writer.u16(UInt16(payload.data.count))
        writer.data.append(payload.data)
        return writer.data
    }
}

public struct WireError: Error, CustomStringConvertible {
    public let description: String
}

/// Splits the byte stream from the tablet into messages.
public struct WireDecoder {
    private var buffer: [UInt8] = []
    private var offset = 0

    public init() {}

    public mutating func append(_ data: Data) {
        if offset > 0 && offset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            offset = 0
        }
        buffer.append(contentsOf: data)
    }

    /// The next complete message, or nil until more bytes arrive. Unknown message types are skipped.
    public mutating func next() throws -> TabletMessage? {
        while buffer.count - offset >= 3 {
            let type = buffer[offset]
            let length = Int(buffer[offset + 1]) << 8 | Int(buffer[offset + 2])
            guard buffer.count - offset - 3 >= length else { return nil }
            var reader = Reader(bytes: buffer, start: offset + 3, end: offset + 3 + length)
            let message = try Self.decode(type: type, &reader)
            offset += 3 + length
            if offset > 1 << 16 {
                buffer.removeFirst(offset)
                offset = 0
            }
            if let message { return message }
        }
        return nil
    }

    private static func decode(type: UInt8, _ r: inout Reader) throws -> TabletMessage? {
        switch type {
        case Wire.hello:
            let version = Int(try r.u16())
            let width = Double(try r.u16()), height = Double(try r.u16())
            let xdpi = Double(try r.f32()), ydpi = Double(try r.f32())
            return .hello(TabletHello(version: version, width: width, height: height, xdpi: xdpi, ydpi: ydpi))
        case Wire.touch:
            let time = Double(try r.i64()) / 1e9
            let flags = try r.u8()
            let count = Int(try r.u8())
            var fingers: [Finger] = []
            for _ in 0..<count {
                let id = Int(try r.u8())
                let x = Double(try r.f32()), y = Double(try r.f32())
                fingers.append(Finger(id: id, position: Point(x: x, y: y)))
            }
            return .touch(TouchFrame(time: time, fingers: fingers, watchedFromStart: flags & 1 != 0, canceled: flags & 2 != 0))
        case Wire.pen:
            let time = Double(try r.i64()) / 1e9
            guard let action = PenAction(rawValue: try r.u8()) else { return nil }
            let x = Double(try r.f32()), y = Double(try r.f32())
            let pressure = Double(try r.f32()), tilt = Double(try r.f32()), orientation = Double(try r.f32())
            let buttons = try r.u8(), tool = try r.u8()
            return .pen(PenSample(time: time, action: action, position: Point(x: x, y: y), pressure: pressure,
                                  tilt: tilt, orientation: orientation, sideButton: buttons & 1 != 0, eraser: tool == 2))
        default:
            return nil
        }
    }
}

private struct Reader {
    let bytes: [UInt8]
    var position: Int
    let end: Int

    init(bytes: [UInt8], start: Int, end: Int) {
        self.bytes = bytes
        self.position = start
        self.end = end
    }

    mutating func take(_ n: Int) throws -> UInt64 {
        guard position + n <= end else { throw WireError(description: "message too short") }
        var value: UInt64 = 0
        for i in 0..<n { value = value << 8 | UInt64(bytes[position + i]) }
        position += n
        return value
    }

    mutating func u8() throws -> UInt8 { UInt8(try take(1)) }
    mutating func u16() throws -> UInt16 { UInt16(try take(2)) }
    mutating func i64() throws -> Int64 { Int64(bitPattern: try take(8)) }
    mutating func f32() throws -> Float { Float(bitPattern: UInt32(try take(4))) }
}

private struct Writer {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { data.append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xff)]) }
    mutating func f32(_ v: Double) {
        let bits = Float(v).bitPattern
        data.append(contentsOf: [UInt8(bits >> 24), UInt8(bits >> 16 & 0xff), UInt8(bits >> 8 & 0xff), UInt8(bits & 0xff)])
    }
}
