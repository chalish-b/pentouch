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
    public var tapMaxTravel = 30.0
    /// How far fingers must move, in panel pixels, before pan, zoom and rotate start. Rotation is
    /// measured as the arc the fingers travel, so the three are comparable.
    public var panDeadZone = 30.0
    public var zoomDeadZone = 60.0
    public var rotateDeadZone = 60.0
    /// Pan, zoom and rotation each only start while their movement is at least this fraction of the
    /// largest of the other two. Two-finger drags always twist and spread a little, and pinches
    /// drift; this keeps those side effects from starting too, while a deliberately mixed movement
    /// (about as much pinch as pan) can start both.
    public var dominance = 0.6
    /// Motions are judged on what the fingers did in the last `recentWindow` seconds, so drift while
    /// the fingers settle can't decide what a pinch is, and the fingers can pan and then pinch without
    /// lifting. A motion must also have moved at least `recentMinimum` panel pixels in that window,
    /// so drift that builds up during a long pan can't start anything once the pan stops. Only when
    /// nothing is running and the fingers move too slowly to reach that minimum is the first motion
    /// judged on all movement since they landed, so a slow, steady drag still starts.
    public var recentWindow = 0.3
    public var recentMinimum = 15.0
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
    /// Whether we saw the panel go from nothing touching to touching. Until then, fingers may have
    /// been down before we started listening, so we can't know how many there are: sessions only
    /// count once we've watched the panel start from empty.
    private var watchedFromEmpty = false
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
            // The pen showing up ends a finger gesture right away, even while the fingers hold
            // still and the touchscreen has nothing new to report.
            guard var s = session, !s.ignored else { return [] }
            s.ignored = true
            defer { session = s }
            return s.endMotion().map { TimedGesture(time: event.time, gesture: $0) }
        }
        guard event.device == touchscreenDevice else { return [] }

        switch (event.type, event.code) {
        case (EventType.abs, EventCode.mtSlot):
            slot = Int(event.value)
        case (EventType.abs, EventCode.mtTrackingID):
            contacts[slot, default: Contact()].touching = event.value != -1
        case (EventType.abs, EventCode.mtPositionX):
            contacts[slot, default: Contact()].x = Double(event.value)
        case (EventType.abs, EventCode.mtPositionY):
            contacts[slot, default: Contact()].y = Double(event.value)
        case (EventType.key, EventCode.samsungPalm):
            palmDown = event.value != 0
        case (EventType.key, EventCode.btnTouch):
            if event.value != 0 {
                watchedFromEmpty = true
            } else {
                // Nothing is touching the panel any more. Clearing everything here means a lost
                // lift event can't leave a finger stuck forever.
                for slot in contacts.keys { contacts[slot]!.touching = false }
                palmDown = false
                watchedFromEmpty = false
            }
        case (EventType.syn, EventCode.synReport):
            return frame(at: event.time).map { TimedGesture(time: event.time, gesture: $0) }
        default:
            break
        }
        return []
    }

    // MARK: - Frames

    /// Ends any pan, zoom or rotation in progress, for when the input stream stops mid-gesture.
    public mutating func finish() -> [Gesture] {
        defer { session = nil }
        return session?.endMotion() ?? []
    }

    private mutating func frame(at time: Double) -> [Gesture] {
        var landed = 0
        for slot in contacts.keys where contacts[slot]!.beginFrame() { landed += 1 }
        // Fingers count by whether they touch; a position is only needed to follow their movement.
        let touching = contacts.values.count(where: \.touching)
        let fingers = contacts.compactMapValues { $0.touching ? $0.position : nil }
        if session == nil {
            guard touching > 0 else { return [] }
            session = Session(start: time)
            session!.ignored = !watchedFromEmpty
        }
        var s = session!
        var out: [Gesture] = []

        s.landed += landed
        s.maxFingers = max(s.maxFingers, touching)
        for contact in contacts.values { s.maxTravel = max(s.maxTravel, contact.travel) }

        if !s.ignored && (palmDown || penInRange || time - lastPenEvent < config.penGracePeriod) {
            s.ignored = true
            out += s.endMotion()
        }
        if !s.ignored {
            out += twoFingerMotion(&s, touching == 2 ? fingers : [:], at: time)
        }

        if touching == 0 {
            out += s.endMotion()
            // Every finger that landed must have been down at the same time, so a staggered
            // three-finger tap (one lifts before the last lands) does nothing rather than undo.
            if !s.ignored && !s.moved && (2...3).contains(s.maxFingers) && s.landed == s.maxFingers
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
    /// fingers landed passes its dead zone while it dominates the other two (see `dominance`), and
    /// after that follows the fingers frame by frame.
    private func twoFingerMotion(_ s: inout Session, _ fingers: [Int: Point], at time: Double) -> [Gesture] {
        guard fingers.count == 2 else {
            // Lifting or adding a finger restarts the measurement, so the next pair doesn't jump.
            s.pairStart = nil
            s.previous = nil
            s.recent = []
            return []
        }
        let now = Pair(fingers)
        guard let start = s.pairStart, let previous = s.previous, previous.slots == now.slots else {
            s.pairStart = now
            s.previous = now
            s.recent = [(time, now)]
            return []
        }
        s.recent.append((time, now))
        s.recent.removeAll { time - $0.time > config.recentWindow }
        var out: [Gesture] = []

        let total = Movement(from: start, to: now)
        let recent = Movement(from: s.recent.first!.pair, to: now)
        let moving = max(recent.pan, recent.zoom, recent.rotate) >= config.recentMinimum
        let joining = s.panning || s.zooming || s.rotating
        let byTotal = !moving && !joining
        let judged = byTotal ? total : recent
        func dominates(_ mine: Double, _ others: Double...) -> Bool {
            (byTotal || mine >= config.recentMinimum) && mine >= config.dominance * others.max()!
        }

        if !s.panning && total.pan > config.panDeadZone && dominates(judged.pan, judged.zoom, judged.rotate) {
            s.panning = true
            out.append(.panBegan)
        }
        if !s.zooming && total.zoom > config.zoomDeadZone && dominates(judged.zoom, judged.pan, judged.rotate) {
            s.zooming = true
            out.append(.zoomBegan)
        }
        if !s.rotating && total.rotate > config.rotateDeadZone && dominates(judged.rotate, judged.pan, judged.zoom) {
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

/// One multitouch slot. The slot outlives the finger in it: the kernel only sends values that
/// changed, so a new finger landing exactly where the slot's last one lifted arrives without any
/// position at all, and has to inherit the slot's last known position.
private struct Contact {
    var touching = false { didSet { if touching != oldValue { start = nil; seen = false } } }
    var x: Double?
    var y: Double?
    /// Where the current finger was in the first frame it was seen.
    private var start: Point?
    private var seen = false

    var position: Point? {
        guard let x, let y else { return nil }
        return Point(x: x, y: y)
    }

    /// Call once per frame. Returns true in the first frame of a newly landed finger.
    mutating func beginFrame() -> Bool {
        guard touching else { return false }
        if start == nil { start = position }
        defer { seen = true }
        return !seen
    }

    var travel: Double {
        guard touching, let position, let start else { return 0 }
        return hypot(position.x - start.x, position.y - start.y)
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

/// How far two fingers moved between two moments, as the distance each kind of motion covers.
/// Rotation is measured as the arc the fingers travel, so all three are comparable.
private struct Movement {
    let pan: Double
    let zoom: Double
    let rotate: Double

    init(from a: Pair, to b: Pair) {
        pan = distance(a.centroid, b.centroid)
        zoom = abs(b.spread - a.spread)
        rotate = abs(angleDifference(b.angle, a.angle)) * .pi / 180 * b.spread
    }
}

private struct Session {
    let start: Double
    /// Most fingers down at once, and how many landed over the whole session.
    var maxFingers = 0
    var landed = 0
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
    /// The pair over the last `recentWindow` seconds, oldest first.
    var recent: [(time: Double, pair: Pair)] = []

    init(start: Double) { self.start = start }

    mutating func endMotion() -> [Gesture] {
        var out: [Gesture] = []
        if panning { out.append(.panEnded); panning = false }
        if zooming { out.append(.zoomEnded); zooming = false }
        if rotating { out.append(.rotateEnded); rotating = false }
        pairStart = nil
        previous = nil
        recent = []
        return out
    }
}
