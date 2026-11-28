import Foundation

/// A recognised finger gesture. Distances are in touch-panel pixels, in the panel's native
/// (portrait) axes; `screenDelta(_:_:rotation:)` turns them into on-screen directions.
public enum Gesture: Equatable, Sendable {
    case tap(fingers: Int)
    case panBegan, pan(dx: Double, dy: Double), panEnded
    /// `scale` is the change in finger spread since the previous event (1.1 = fingers 10% further apart).
    case zoomBegan, zoom(scale: Double), zoomEnded
    /// Clockwise as seen on the panel, since the previous event.
    case rotateBegan, rotate(degrees: Double), rotateEnded
}

public struct TimedGesture: Equatable, Sendable {
    public let time: Double
    public let gesture: Gesture
}

public struct GestureConfig: Sendable {
    /// A tap is short and keeps every finger nearly still.
    public var tapMaxDuration = 0.35
    public var tapMaxTravel = 40.0
    /// How far fingers must move, in panel pixels, before pan, zoom and rotate start. Rotation is
    /// measured as the arc the fingers travel, so the three are comparable.
    public var panDeadZone = 30.0
    public var zoomDeadZone = 60.0
    public var rotateDeadZone = 60.0
    /// A zoom or rotation only starts while it accounts for at least this share of the finger
    /// movement compared to panning. Two-finger drags always twist and spread a little, and this
    /// keeps that from turning a pan into a zoom or rotation.
    public var dominance = 0.6
    /// Fingers are ignored for this long after the pen was last seen, so a palm that lands just as
    /// the pen lifts off doesn't count as a gesture.
    public var penGracePeriod = 0.3

    public init() {}
}

/// Turns raw touchscreen and pen events into gestures.
///
/// A touch session runs from the first finger down until every finger is up. Fingers only count
/// while the pen is out of range and the panel reports no palm; once either happens, the rest of
/// the session is ignored. That is what keeps the drawing hand's palm from triggering anything.
public struct GestureRecognizer {
    public var config: GestureConfig
    public var touchscreenDevice: String?
    public var penDevice: String?

    private var slot = 0
    private var contacts: [Int: Contact] = [:]
    private var palmDown = false
    private var penInRange = false
    private var lastPenEvent = -Double.infinity
    private var session: Session?

    public init(config: GestureConfig = GestureConfig(), touchscreenDevice: String? = nil, penDevice: String? = nil) {
        self.config = config
        self.touchscreenDevice = touchscreenDevice
        self.penDevice = penDevice
    }

    public mutating func process(_ event: InputEvent) -> [TimedGesture] {
        if event.device == penDevice {
            lastPenEvent = event.time
            if event.type == EventType.key && event.code == EventCode.penInRange {
                penInRange = event.value != 0
            }
            return []
        }
        guard event.device == touchscreenDevice else { return [] }

        switch (event.type, event.code) {
        case (EventType.abs, EventCode.mtSlot):
            slot = Int(event.value)
        case (EventType.abs, EventCode.mtTrackingID):
            if event.value == -1 { contacts[slot] = nil } else { contacts[slot] = Contact() }
        case (EventType.abs, EventCode.mtPositionX):
            contacts[slot, default: Contact()].setX(Double(event.value))
        case (EventType.abs, EventCode.mtPositionY):
            contacts[slot, default: Contact()].setY(Double(event.value))
        case (EventType.key, EventCode.samsungPalm):
            palmDown = event.value != 0
        case (EventType.syn, EventCode.synReport):
            return frame(at: event.time).map { TimedGesture(time: event.time, gesture: $0) }
        default:
            break
        }
        return []
    }

    // MARK: - Frames

    private mutating func frame(at time: Double) -> [Gesture] {
        let fingers = contacts.compactMapValues(\.position)
        if session == nil {
            guard !fingers.isEmpty else { return [] }
            session = Session(start: time)
        }
        var s = session!
        var out: [Gesture] = []

        s.maxFingers = max(s.maxFingers, fingers.count)
        for contact in contacts.values { s.maxTravel = max(s.maxTravel, contact.travel) }

        if !s.ignored && (palmDown || penInRange || time - lastPenEvent < config.penGracePeriod) {
            s.ignored = true
            out += s.endMotion()
        }
        if !s.ignored {
            out += twoFingerMotion(&s, fingers)
        }

        if fingers.isEmpty {
            out += s.endMotion()
            if !s.ignored && !s.moved && (2...3).contains(s.maxFingers)
                && time - s.start <= config.tapMaxDuration && s.maxTravel <= config.tapMaxTravel {
                out.append(.tap(fingers: s.maxFingers))
            }
            session = nil
        } else {
            session = s
        }
        return out
    }

    /// Pan, zoom and rotate from exactly two fingers. Each starts once its own movement since the
    /// fingers landed passes its dead zone, and after that follows the fingers frame by frame.
    private func twoFingerMotion(_ s: inout Session, _ fingers: [Int: Point]) -> [Gesture] {
        guard fingers.count == 2 else {
            // Lifting or adding a finger restarts the measurement, so the next pair doesn't jump.
            s.pairStart = nil
            s.previous = nil
            return []
        }
        let now = Pair(fingers)
        guard let start = s.pairStart, let previous = s.previous, previous.slots == now.slots else {
            s.pairStart = now
            s.previous = now
            return []
        }
        var out: [Gesture] = []

        let panTravel = distance(now.centroid, start.centroid)
        let zoomTravel = abs(now.spread - start.spread)
        let rotateTravel = abs(angleDifference(now.angle, start.angle)) * .pi / 180 * now.spread

        if !s.panning && panTravel > config.panDeadZone
            && panTravel >= config.dominance * max(zoomTravel, rotateTravel) {
            s.panning = true
            out.append(.panBegan)
        }
        if !s.zooming && zoomTravel > config.zoomDeadZone
            && zoomTravel >= config.dominance * max(panTravel, rotateTravel) {
            s.zooming = true
            out.append(.zoomBegan)
        }
        if !s.rotating && rotateTravel > config.rotateDeadZone
            && rotateTravel >= config.dominance * max(panTravel, zoomTravel) {
            s.rotating = true
            out.append(.rotateBegan)
        }

        if s.panning {
            out.append(.pan(dx: now.centroid.x - previous.centroid.x, dy: now.centroid.y - previous.centroid.y))
        }
        if s.zooming && previous.spread > 0 {
            out.append(.zoom(scale: now.spread / previous.spread))
        }
        if s.rotating {
            out.append(.rotate(degrees: angleDifference(now.angle, previous.angle)))
        }
        s.previous = now
        return out
    }
}

// MARK: - Geometry

/// Converts a movement measured on the touch panel (always in its native portrait axes) into
/// on-screen axes for Android's current display rotation (`Surface.ROTATION_*`, 0–3).
public func screenDelta(_ dx: Double, _ dy: Double, rotation: Int) -> (dx: Double, dy: Double) {
    switch rotation & 3 {
    case 1: (dy, -dx)
    case 2: (-dx, -dy)
    case 3: (-dy, dx)
    default: (dx, dy)
    }
}

struct Point {
    var x: Double
    var y: Double
}

private func distance(_ a: Point, _ b: Point) -> Double { hypot(a.x - b.x, a.y - b.y) }

/// `a - b` in degrees, wrapped into -180..<180.
private func angleDifference(_ a: Double, _ b: Double) -> Double {
    var d = (a - b).truncatingRemainder(dividingBy: 360)
    if d >= 180 { d -= 360 }
    if d < -180 { d += 360 }
    return d
}

// MARK: - State

private struct Contact {
    var x: Double?
    var y: Double?
    var startX: Double?
    var startY: Double?

    mutating func setX(_ value: Double) { x = value; if startX == nil { startX = value } }
    mutating func setY(_ value: Double) { y = value; if startY == nil { startY = value } }

    var position: Point? {
        guard let x, let y else { return nil }
        return Point(x: x, y: y)
    }
    var travel: Double {
        guard let x, let y, let startX, let startY else { return 0 }
        return hypot(x - startX, y - startY)
    }
}

/// Two fingers, identified by their touch slots.
private struct Pair {
    let slots: [Int]
    let centroid: Point
    let spread: Double
    /// Direction from the first finger to the second, in degrees (clockwise, since y points down).
    let angle: Double

    init(_ fingers: [Int: Point]) {
        slots = fingers.keys.sorted()
        let a = fingers[slots[0]]!, b = fingers[slots[1]]!
        centroid = Point(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        spread = hypot(b.x - a.x, b.y - a.y)
        angle = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
    }
}

private struct Session {
    let start: Double
    var maxFingers = 0
    var maxTravel = 0.0
    /// Set once a palm or the pen shows up; nothing in this session counts after that.
    var ignored = false
    /// Set once any pan, zoom or rotation started, so the session can't also end as a tap.
    var moved = false
    var panning = false { didSet { if panning { moved = true } } }
    var zooming = false { didSet { if zooming { moved = true } } }
    var rotating = false { didSet { if rotating { moved = true } } }
    var pairStart: Pair?
    var previous: Pair?

    init(start: Double) { self.start = start }

    mutating func endMotion() -> [Gesture] {
        var out: [Gesture] = []
        if panning { out.append(.panEnded); panning = false }
        if zooming { out.append(.zoomEnded); zooming = false }
        if rotating { out.append(.rotateEnded); rotating = false }
        pairStart = nil
        previous = nil
        return out
    }
}
